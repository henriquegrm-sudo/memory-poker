-- Memory Poker V2.4.5
-- Unique room avatars, single-player match ending, and host-called final round.

alter table public.rooms
  add column if not exists final_round_number integer;

-- Preserve existing avatar choices where unique; replace only duplicates.
do $$
declare
  v_room record;
  v_player record;
  v_pool text[] := array[
    '🦊','🦉','🐺','🦁','🐈‍⬛','🦅','🐻','🐉','🐯','🦄','🐸','🐵',
    '🐼','🐨','🦝','🦔','🐙','🦋','🐬','🦜','🦚','🐧','🐮','🐹'
  ];
  v_used text[];
  v_avatar text;
begin
  for v_room in select distinct room_id from public.room_players loop
    v_used := array[]::text[];
    for v_player in
      select user_id,avatar from public.room_players
      where room_id=v_room.room_id order by joined_at,user_id
    loop
      v_avatar := v_player.avatar;
      if v_avatar is null or v_avatar=any(v_used) then
        select pool.avatar into v_avatar
        from unnest(v_pool) with ordinality as pool(avatar,ord)
        where not (pool.avatar=any(v_used))
        order by pool.ord limit 1;
        if v_avatar is not null then
          update public.room_players
          set avatar=v_avatar
          where room_id=v_room.room_id and user_id=v_player.user_id;
        end if;
      end if;
      if v_avatar is not null then
        v_used := array_append(v_used,v_avatar);
      end if;
    end loop;
  end loop;
end $$;

-- Assign each joining player the first available avatar in the room.
-- Returning members keep their avatar unless another currently connected player
-- has taken it in the meantime.
create or replace function public.join_room(
  p_code text, p_display_name text, p_avatar text default '🦊', p_password text default null
) returns uuid
language plpgsql security definer set search_path = public, auth, extensions
as $$
declare
  v_room public.rooms%rowtype;
  v_uid uuid := auth.uid();
  v_avatar text;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  select * into v_room from public.rooms where code=upper(trim(p_code)) and status='lobby' for update;
  if not found then raise exception 'Room not found or the game has already started.'; end if;
  if v_room.password_hash is not null and crypt(coalesce(p_password,''),v_room.password_hash) <> v_room.password_hash then
    raise exception 'Incorrect room password.';
  end if;

  update public.room_players set is_connected=false
    where room_id=v_room.id and last_seen_at < clock_timestamp()-interval '20 seconds';

  if (select count(*) from public.room_players where room_id=v_room.id and is_connected) >= 8
     and not exists(select 1 from public.room_players where room_id=v_room.id and user_id=v_uid) then
    raise exception 'This room is full.';
  end if;

  select rp.avatar into v_avatar
    from public.room_players rp
    where rp.room_id=v_room.id and rp.user_id=v_uid;

  if v_avatar is null or exists(
    select 1 from public.room_players rp
    where rp.room_id=v_room.id and rp.user_id<>v_uid
      and rp.is_connected and rp.avatar=v_avatar
  ) then
    select pool.avatar into v_avatar
    from unnest(array[
      '🦊','🦉','🐺','🦁','🐈‍⬛','🦅','🐻','🐉','🐯','🦄','🐸','🐵',
      '🐼','🐨','🦝','🦔','🐙','🦋','🐬','🦜','🦚','🐧','🐮','🐹'
    ]::text[]) with ordinality as pool(avatar,ord)
    where not exists(
      select 1 from public.room_players rp
      where rp.room_id=v_room.id and rp.user_id<>v_uid
        and rp.is_connected and rp.avatar=pool.avatar
    )
    order by pool.ord limit 1;
  end if;

  if v_avatar is null then raise exception 'No unique avatar is available.'; end if;

  insert into public.room_players(room_id,user_id,display_name,avatar,is_ready,is_connected,last_seen_at)
  values(v_room.id,v_uid,trim(p_display_name),v_avatar,false,true,clock_timestamp())
  on conflict(room_id,user_id) do update
    set display_name=excluded.display_name,avatar=excluded.avatar,
        is_connected=true,is_ready=false,last_seen_at=clock_timestamp();

  return v_room.id;
end $$;

-- A player leaving an active match is retained as disconnected so their score
-- remains on the final scoreboard. If only one connected player remains, finish.
create or replace function public.leave_room(p_room_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
  v_remaining integer;
  v_new_host uuid;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;

  if v_room.status='playing' then
    update public.room_players
      set is_connected=false,is_ready=false,last_seen_at=clock_timestamp()
      where room_id=p_room_id and user_id=auth.uid();

    if v_room.host_id=auth.uid() then
      select user_id into v_new_host
      from public.room_players
      where room_id=p_room_id and is_connected
        and last_seen_at>clock_timestamp()-interval '20 seconds'
      order by joined_at limit 1;

      if v_new_host is null then
        select user_id into v_new_host
        from public.room_players
        where room_id=p_room_id
        order by joined_at limit 1;
      end if;

      if v_new_host is not null then
        update public.rooms set host_id=v_new_host where id=p_room_id;
      end if;
    end if;

    select count(*) into v_remaining
    from public.room_players
    where room_id=p_room_id and is_connected
      and last_seen_at>clock_timestamp()-interval '20 seconds';

    if v_remaining<=1 then
      update public.rooms
      set status='finished',phase='finished',phase_ends_at=null
      where id=p_room_id;
    end if;
  else
    delete from public.room_players where room_id=p_room_id and user_id=auth.uid();

    if not exists(select 1 from public.room_players where room_id=p_room_id) then
      delete from public.rooms where id=p_room_id;
    else
      if v_room.host_id=auth.uid() then
        select user_id into v_new_host
        from public.room_players
        where room_id=p_room_id and is_connected
        order by joined_at limit 1;
        if v_new_host is null then
          select user_id into v_new_host
          from public.room_players where room_id=p_room_id order by joined_at limit 1;
        end if;
        update public.rooms set host_id=v_new_host where id=p_room_id;
      end if;

      if v_room.status<>'finished' then
        select count(*) into v_remaining
        from public.room_players
        where room_id=p_room_id and is_connected
          and last_seen_at>clock_timestamp()-interval '20 seconds';
        if v_remaining<=1 then
          update public.rooms
          set status='finished',phase='finished',phase_ends_at=null
          where id=p_room_id;
        end if;
      end if;
    end if;
  end if;
end $$;

-- The host can mark the next round as the final round in Unlimited mode.
create or replace function public.call_last_round(p_room_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
declare v_room public.rooms%rowtype;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;

  if v_room.host_id<>auth.uid() then raise exception 'Only the host can call the last round.'; end if;
  if v_room.round_limit<>100 then raise exception 'This option is only available in Unlimited mode.'; end if;
  if v_room.phase not in ('memorize','select','reveal') then raise exception 'A match must be in progress.'; end if;
  if v_room.final_round_number is not null then raise exception 'The last round has already been called.'; end if;

  update public.rooms
  set final_round_number=current_round+1
  where id=p_room_id;
end $$;

-- Start the final round normally, then finish the match after its reveal.
create or replace function public.start_memory_round(p_room_id uuid)
returns uuid language plpgsql security definer set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
  v_round_id uuid;
  v_board jsonb;
  v_shared jsonb;
  v_connected integer;
  v_unready integer;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;

  if v_room.phase='lobby' then
    if v_room.host_id<>auth.uid() then raise exception 'Only the host can start the game.'; end if;
    select count(*),count(*) filter(where not is_ready)
      into v_connected,v_unready
    from public.room_players
    where room_id=p_room_id and is_connected
      and last_seen_at>clock_timestamp()-interval '20 seconds';
    if v_connected<2 then raise exception 'At least two connected players are required.'; end if;
    if v_unready>0 then raise exception 'Everyone must be ready before the host can start.'; end if;
  elsif v_room.phase='reveal' then
    if v_room.phase_ends_at is null or v_room.phase_ends_at>clock_timestamp() then
      raise exception 'The next round is not ready yet.';
    end if;
  else
    raise exception 'A round is already in progress or the match has finished.';
  end if;

  if v_room.current_round>=v_room.round_limit
     or (v_room.final_round_number is not null and v_room.current_round>=v_room.final_round_number) then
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
  update public.rooms set status='playing',current_round=current_round+1,
    phase='memorize',phase_ends_at=clock_timestamp()+interval '20 seconds'
  where id=p_room_id;
  return v_round_id;
end $$;

-- Reset the final-round marker when the host starts a fresh match.
create or replace function public.reset_memory_match(p_room_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  if not exists(select 1 from public.rooms where id=p_room_id and host_id=auth.uid() and phase='finished') then
    raise exception 'Only the host can restart a finished match.';
  end if;
  delete from public.rounds where room_id=p_room_id;
  update public.room_players set points=0,is_ready=false where room_id=p_room_id;
  update public.rooms set status='lobby',current_round=0,phase='lobby',phase_ends_at=null,
    final_round_number=null
  where id=p_room_id;
end $$;

revoke all on function public.call_last_round(uuid) from public,anon;
grant execute on function public.call_last_round(uuid) to authenticated;
revoke all on function public.leave_room(uuid) from public,anon;
grant execute on function public.leave_room(uuid) to authenticated;
revoke all on function public.join_room(text,text,text,text) from public,anon;
grant execute on function public.join_room(text,text,text,text) to authenticated;
revoke all on function public.start_memory_round(uuid) from public,anon;
grant execute on function public.start_memory_round(uuid) to authenticated;
revoke all on function public.reset_memory_match(uuid) from public,anon;
grant execute on function public.reset_memory_match(uuid) to authenticated;
