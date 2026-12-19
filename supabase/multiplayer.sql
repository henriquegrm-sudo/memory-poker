
-- Memory Poker multiplayer + timed game migration.
-- Run this in Supabase SQL Editor after enabling Anonymous Sign-Ins
-- (Authentication -> Providers -> Anonymous Sign-Ins).
create extension if not exists pgcrypto;
alter table public.room_players add column if not exists last_seen_at timestamptz not null default now();

-- Avoid recursive RLS policies by checking membership in a definer function.
create or replace function public.is_room_member(check_room_id uuid)
returns boolean language sql stable security definer set search_path = public
as $$
  select exists(select 1 from public.room_players rp
    where rp.room_id = check_room_id and rp.user_id = auth.uid());
$$;
revoke all on function public.is_room_member(uuid) from public;
grant execute on function public.is_room_member(uuid) to authenticated;

drop policy if exists "room members can view their rooms" on public.rooms;
drop policy if exists "room members can view player list" on public.room_players;
drop policy if exists "room members can view round history" on public.rounds;
drop policy if exists "members read rooms" on public.rooms;
create policy "members read rooms" on public.rooms for select to authenticated
using (public.is_room_member(id));
drop policy if exists "members read players" on public.room_players;
create policy "members read players" on public.room_players for select to authenticated
using (public.is_room_member(room_id));
drop policy if exists "members read rounds" on public.rounds;
create policy "members read rounds" on public.rounds for select to authenticated
using (public.is_room_member(room_id));

-- The client must never read private selections directly.
drop policy if exists "players read own selections" on public.player_selections;
create policy "players read own selections" on public.player_selections for select to authenticated
using (user_id = auth.uid());

create or replace function public.create_room(
  p_display_name text, p_avatar text default '🦊',
  p_round_limit integer default 10, p_password text default null
) returns uuid
language plpgsql security definer set search_path = public, auth, extensions
as $$
declare v_room_id uuid; v_code text; v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  if char_length(trim(p_display_name)) not between 1 and 18 then raise exception 'Name must be 1–18 characters.'; end if;
  if p_round_limit not in (5,10,15,30,100) then raise exception 'Invalid match length.'; end if;
  loop
    v_code := upper(substr(encode(gen_random_bytes(5),'hex'),1,5));
    exit when not exists(select 1 from public.rooms where code=v_code);
  end loop;
  insert into public.rooms(code,host_id,password_hash,round_limit)
  values(v_code,v_uid,case when coalesce(p_password,'')='' then null else crypt(p_password,gen_salt('bf')) end,p_round_limit)
  returning id into v_room_id;
  insert into public.room_players(room_id,user_id,display_name,avatar,is_ready)
  values(v_room_id,v_uid,trim(p_display_name),coalesce(nullif(p_avatar,''),'🦊'),false);
  return v_room_id;
end $$;

create or replace function public.join_room(
  p_code text, p_display_name text, p_avatar text default '🦊', p_password text default null
) returns uuid
language plpgsql security definer set search_path = public, auth, extensions
as $$
declare v_room public.rooms%rowtype; v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  select * into v_room from public.rooms where code=upper(trim(p_code)) and status='lobby';
  if not found then raise exception 'Room not found or the game has already started.'; end if;
  if v_room.password_hash is not null and crypt(coalesce(p_password,''),v_room.password_hash) <> v_room.password_hash then
    raise exception 'Incorrect room password.';
  end if;
  update public.room_players set is_connected=false
    where room_id=v_room.id and last_seen_at < clock_timestamp()-interval '20 seconds';
  if (select count(*) from public.room_players where room_id=v_room.id and is_connected) >= 8 then raise exception 'This room is full.'; end if;
  insert into public.room_players(room_id,user_id,display_name,avatar,is_ready,is_connected)
  values(v_room.id,v_uid,trim(p_display_name),coalesce(nullif(p_avatar,''),'🦊'),false,true)
  on conflict(room_id,user_id) do update set display_name=excluded.display_name,avatar=excluded.avatar,is_connected=true,is_ready=false;
  return v_room.id;
end $$;

create or replace function public.set_player_ready(p_room_id uuid, p_ready boolean)
returns void language plpgsql security definer set search_path=public
as $$
declare v_count integer; v_ready integer;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  update public.room_players set is_ready=p_ready,is_connected=true,last_seen_at=clock_timestamp() where room_id=p_room_id and user_id=auth.uid();
  select count(*),count(*) filter(where is_ready and is_connected and last_seen_at > clock_timestamp()-interval '20 seconds')
    into v_count,v_ready from public.room_players where room_id=p_room_id and is_connected and last_seen_at > clock_timestamp()-interval '20 seconds';
  if v_count >= 2 and v_count=v_ready then
    -- Everyone is ready: begin the first round automatically.
    perform public.start_memory_round(p_room_id);
  end if;
end $$;

create or replace function public.start_memory_round(p_room_id uuid)
returns uuid language plpgsql security definer set search_path=public
as $$
declare v_room public.rooms%rowtype; v_round_id uuid; v_board jsonb; v_shared jsonb;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;
  if v_room.host_id <> auth.uid() and not (
    (select count(*) from public.room_players where room_id=p_room_id and is_connected and last_seen_at > clock_timestamp()-interval '20 seconds') >= 2
    and not exists(select 1 from public.room_players where room_id=p_room_id and is_connected and last_seen_at > clock_timestamp()-interval '20 seconds' and not is_ready)
  ) then raise exception 'Only the host can start a round, unless everyone is ready.'; end if;
  if v_room.phase not in ('lobby','reveal') then raise exception 'A round is already in progress.'; end if;
  if (select count(*) from public.room_players where room_id=p_room_id and is_connected and last_seen_at > clock_timestamp()-interval '20 seconds') < 2 then
    raise exception 'At least two connected players are required.';
  end if;
  if v_room.current_round >= v_room.round_limit then
    update public.rooms set status='finished',phase='finished',phase_ends_at=null where id=p_room_id;
    return null;
  end if;
  with cards as (
    select jsonb_build_object('rank',r.rank,'suit',s.suit,'red',s.suit in ('♥','♦'),'id',r.rank||s.suit) card,
      row_number() over(order by random()) rn
    from unnest(array['A','K','Q','J','10','9','8','7','6','5','4','3','2']) r(rank)
    cross join unnest(array['♠','♥','♦','♣']) s(suit)
  )
  select jsonb_agg(card order by rn) filter(where rn<=16),
         jsonb_agg(card order by rn) filter(where rn between 17 and 19)
  into v_board,v_shared from cards;
  insert into public.rounds(room_id,round_number,board,shared_cards)
  values(p_room_id,v_room.current_round+1,v_board,v_shared) returning id into v_round_id;
  delete from public.player_selections where round_id in (select id from public.rounds where room_id=p_room_id);
  update public.room_players set is_ready=false where room_id=p_room_id;
  update public.rooms set status='playing',current_round=current_round+1,phase='memorize',
    phase_ends_at=clock_timestamp()+interval '20 seconds' where id=p_room_id;
  return v_round_id;
end $$;

create or replace function public.submit_selection(
  p_room_id uuid, p_positions integer[], p_last_hovered integer default null, p_lock boolean default true
) returns boolean language plpgsql security definer set search_path=public
as $$
declare v_room public.rooms%rowtype; v_round_id uuid; v_connected integer; v_locked integer;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;
  if v_room.phase <> 'select' or v_room.phase_ends_at <= clock_timestamp() then raise exception 'Selection time has ended.'; end if;
  if exists(select 1 from public.player_selections ps join public.rounds r on r.id=ps.round_id
    where r.room_id=p_room_id and r.round_number=v_room.current_round and ps.user_id=auth.uid() and ps.submitted_at is not null) then
    raise exception 'Your selections are already locked.';
  end if;
  if cardinality(p_positions) > 2 or (cardinality(p_positions)=2 and p_positions[1]=p_positions[2]) or
     exists(select 1 from unnest(p_positions) x where x < 1 or x > 16) or
     (p_lock and cardinality(p_positions) <> 2) then
    raise exception 'Choose two different cards before locking in.';
  end if;
  select id into v_round_id from public.rounds where room_id=p_room_id and round_number=v_room.current_round;
  insert into public.player_selections(round_id,user_id,selected_positions,last_hovered_position,submitted_at,updated_at)
  values(v_round_id,auth.uid(),p_positions,p_last_hovered,case when p_lock then clock_timestamp() else null end,clock_timestamp())
  on conflict(round_id,user_id) do update set selected_positions=excluded.selected_positions,
    last_hovered_position=excluded.last_hovered_position,submitted_at=case when p_lock then clock_timestamp() else null end,
    updated_at=clock_timestamp();
  select count(*) into v_connected from public.room_players where room_id=p_room_id and is_connected and last_seen_at > clock_timestamp()-interval '20 seconds';
  select count(*) into v_locked from public.player_selections ps
    join public.room_players rp on rp.room_id=p_room_id and rp.user_id=ps.user_id
    where ps.round_id=v_round_id and ps.submitted_at is not null and rp.is_connected and rp.last_seen_at > clock_timestamp()-interval '20 seconds';
  if v_connected >= 1 and v_locked=v_connected then
    perform public.finish_selection_phase(p_room_id,false);
  end if;
  return true;
end $$;

create or replace function public.finish_selection_phase(p_room_id uuid, p_timeout boolean default false)
returns void language plpgsql security definer set search_path=public
as $$
declare v_room public.rooms%rowtype; v_round_id uuid; v_uid uuid; v_positions integer[]; v_last integer;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;
  if v_room.phase <> 'select' then return; end if;
  if not p_timeout and v_room.phase_ends_at > clock_timestamp() then
    if exists(select 1 from public.room_players rp where rp.room_id=p_room_id and rp.is_connected
      and not exists(select 1 from public.player_selections ps join public.rounds r on r.id=ps.round_id
        where r.room_id=p_room_id and r.round_number=v_room.current_round and ps.user_id=rp.user_id and ps.submitted_at is not null))
    then return; end if;
  end if;
  select id into v_round_id from public.rounds where room_id=p_room_id and round_number=v_room.current_round;
  for v_uid in select user_id from public.room_players where room_id=p_room_id and is_connected and last_seen_at > clock_timestamp()-interval '20 seconds' loop
    select selected_positions,last_hovered_position into v_positions,v_last
      from public.player_selections where round_id=v_round_id and user_id=v_uid;
    if v_positions is null then v_positions := '{}'; end if;
    if cardinality(v_positions)=0 and v_last between 1 and 16 then v_positions := array[v_last]; end if;
    while cardinality(v_positions)<2 loop
      select x into v_last from generate_series(1,16) x
      where not (x=any(v_positions)) order by random() limit 1;
      v_positions := array_append(v_positions,v_last);
    end loop;
    insert into public.player_selections(round_id,user_id,selected_positions,submitted_at,updated_at)
    values(v_round_id,v_uid,v_positions,clock_timestamp(),clock_timestamp())
    on conflict(round_id,user_id) do update set selected_positions=v_positions,
      submitted_at=coalesce(public.player_selections.submitted_at,clock_timestamp()),updated_at=clock_timestamp();
  end loop;
  update public.rounds r set result=jsonb_build_object(
    'selections',(select coalesce(jsonb_agg(jsonb_build_object('user_id',ps.user_id,'positions',ps.selected_positions) order by ps.user_id),'[]'::jsonb)
      from public.player_selections ps where ps.round_id=v_round_id))
    where r.id=v_round_id;
  update public.rooms set phase='reveal',phase_ends_at=null where id=p_room_id;
end $$;

create or replace function public.advance_room_phase(p_room_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
declare v_room public.rooms%rowtype;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;
  if v_room.phase_ends_at is null or v_room.phase_ends_at > clock_timestamp() then return; end if;
  if v_room.phase='memorize' then
    update public.rooms set phase='select',phase_ends_at=clock_timestamp()+interval '20 seconds' where id=p_room_id;
  elsif v_room.phase='select' then
    perform public.finish_selection_phase(p_room_id,true);
  end if;
end $$;

create or replace function public.leave_room(p_room_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
begin
  delete from public.room_players where room_id=p_room_id and user_id=auth.uid();
  if not exists(select 1 from public.room_players where room_id=p_room_id) then
    delete from public.rooms where id=p_room_id;
  elsif exists(select 1 from public.rooms where id=p_room_id and host_id=auth.uid()) then
    update public.rooms set host_id=(select user_id from public.room_players where room_id=p_room_id order by joined_at limit 1)
      where id=p_room_id;
  end if;
end $$;

revoke all on function public.create_room(text,text,integer,text) from public, anon;
revoke all on function public.join_room(text,text,text,text) from public, anon;
revoke all on function public.set_player_ready(uuid,boolean) from public, anon;
revoke all on function public.start_memory_round(uuid) from public, anon;
revoke all on function public.submit_selection(uuid,integer[],integer,boolean) from public, anon;
revoke all on function public.advance_room_phase(uuid) from public, anon;
revoke all on function public.leave_room(uuid) from public, anon;
grant execute on function public.create_room(text,text,integer,text) to authenticated;
grant execute on function public.join_room(text,text,text,text) to authenticated;
grant execute on function public.set_player_ready(uuid,boolean) to authenticated;
grant execute on function public.start_memory_round(uuid) to authenticated;
grant execute on function public.submit_selection(uuid,integer[],integer,boolean) to authenticated;
revoke all on function public.finish_selection_phase(uuid,boolean) from public, anon, authenticated;
grant execute on function public.advance_room_phase(uuid) to authenticated;
grant execute on function public.leave_room(uuid) to authenticated;

-- Enable database change broadcasts (ignore if tables are already published).
do $$ begin
  alter publication supabase_realtime add table public.rooms;
exception when duplicate_object then null; when undefined_object then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.room_players;
exception when duplicate_object then null; when undefined_object then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.rounds;
exception when duplicate_object then null; when undefined_object then null; end $$;

create or replace function public.set_room_round_limit(p_room_id uuid,p_round_limit integer)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  if not exists(select 1 from public.rooms where id=p_room_id and host_id=auth.uid() and phase='lobby') then
    raise exception 'Only the host can change match length in the lobby.';
  end if;
  if p_round_limit not in (5,10,15,30,100) then raise exception 'Invalid match length.'; end if;
  update public.rooms set round_limit=p_round_limit where id=p_room_id;
end $$;
revoke all on function public.set_room_round_limit(uuid,integer) from public, anon;
grant execute on function public.set_room_round_limit(uuid,integer) to authenticated;

create or replace function public.heartbeat_room(p_room_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not exists(select 1 from public.room_players where room_id=p_room_id and user_id=auth.uid()) then
    raise exception 'You are not in this room.';
  end if;
  update public.room_players set is_connected=false
    where room_id=p_room_id and user_id<>auth.uid() and last_seen_at < clock_timestamp()-interval '20 seconds';
  update public.room_players set is_connected=true,last_seen_at=clock_timestamp()
    where room_id=p_room_id and user_id=auth.uid();
  if exists(select 1 from public.rooms where id=p_room_id and phase='select') then
    perform public.finish_selection_phase(p_room_id,false);
  end if;
end $$;
revoke all on function public.heartbeat_room(uuid) from public, anon;
grant execute on function public.heartbeat_room(uuid) to authenticated;
