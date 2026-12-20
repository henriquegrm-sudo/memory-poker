-- Memory Poker V2.4.8 room management
-- Apply once in Supabase SQL Editor after the V2.4.7 migrations.

alter table public.rooms
  add column if not exists room_name text not null default 'Private Table';

-- Room creation with an explicit room name and optional password.
-- Passwords are stored only as bcrypt hashes.
create or replace function public.create_room(
  p_display_name text,
  p_avatar text,
  p_round_limit integer,
  p_password text,
  p_room_name text
) returns uuid
language plpgsql
security definer
set search_path = public, auth, extensions
as $$
declare
  v_room_id uuid;
  v_code text;
  v_uid uuid := auth.uid();
  v_room_name text := trim(coalesce(p_room_name,''));
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;
  if char_length(trim(p_display_name)) not between 1 and 18 then
    raise exception 'Name must be 1–18 characters.';
  end if;
  if char_length(v_room_name) not between 1 and 30 then
    raise exception 'Room name must be 1–30 characters.';
  end if;
  if p_round_limit not in (5,10,15,30,100) then
    raise exception 'Invalid match length.';
  end if;

  loop
    v_code := upper(substr(encode(gen_random_bytes(5),'hex'),1,5));
    exit when not exists(select 1 from public.rooms where code=v_code);
  end loop;

  insert into public.rooms(code,room_name,host_id,password_hash,round_limit)
  values(
    v_code,
    v_room_name,
    v_uid,
    case when coalesce(p_password,'')='' then null else crypt(p_password,gen_salt('bf')) end,
    p_round_limit
  )
  returning id into v_room_id;

  insert into public.room_players(room_id,user_id,display_name,avatar,is_ready,is_connected,last_seen_at)
  values(v_room_id,v_uid,trim(p_display_name),'🦊',false,true,clock_timestamp());

  return v_room_id;
end;
$$;

-- Permanently remove the current player from the room.
-- This is distinct from navigating Home or temporarily disconnecting.
create or replace function public.leave_game_room(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_room public.rooms%rowtype;
  v_remaining integer;
  v_member_count integer;
  v_new_host uuid;
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;

  select * into v_room
  from public.rooms
  where id=p_room_id
  for update;

  if not found then return; end if;

  if not exists(
    select 1 from public.room_players
    where room_id=p_room_id and user_id=v_uid
  ) then
    return;
  end if;

  -- Remove private in-progress choices and the player's vote with membership.
  delete from public.player_selections
  where user_id=v_uid
    and round_id in (select id from public.rounds where room_id=p_room_id);

  -- Remove the departing player's entries from stored round summaries too.
  update public.rounds r
  set result =
    case when r.result is null then null else
      jsonb_set(
        jsonb_set(
          r.result,
          '{selections}',
          coalesce((
            select jsonb_agg(item)
            from jsonb_array_elements(coalesce(r.result->'selections','[]'::jsonb)) item
            where item->>'user_id' <> v_uid::text
          ),'[]'::jsonb),
          true
        ),
        '{hand_results}',
        coalesce((
          select jsonb_agg(item)
          from jsonb_array_elements(coalesce(r.result->'hand_results','[]'::jsonb)) item
          where item->>'user_id' <> v_uid::text
        ),'[]'::jsonb),
        true
      )
    end,
    winner_id=case when r.winner_id=v_uid then null else r.winner_id end
  where r.room_id=p_room_id;

  -- Also clear the winner reference if the departing player won a stored round.
  update public.rounds r
  set result=jsonb_set(
        coalesce(r.result,'{}'::jsonb),
        '{winner_id}',
        case when r.result->>'winner_id'=v_uid::text then 'null'::jsonb
             else coalesce(r.result->'winner_id','null'::jsonb) end,
        true
      )
  where r.room_id=p_room_id
    and (r.result->>'winner_id'=v_uid::text or r.winner_id=v_uid);

  delete from public.room_players
  where room_id=p_room_id and user_id=v_uid;

  select count(*) into v_remaining
  from public.room_players
  where room_id=p_room_id
    and is_connected
    and last_seen_at>clock_timestamp()-interval '20 seconds';

  select count(*) into v_member_count
  from public.room_players
  where room_id=p_room_id;

  if v_member_count=0 then
    delete from public.rooms where id=p_room_id;
    return;
  end if;

  if v_room.host_id=v_uid then
    select user_id into v_new_host
    from public.room_players
    where room_id=p_room_id and is_connected
      and last_seen_at>clock_timestamp()-interval '20 seconds'
    order by joined_at
    limit 1;

    if v_new_host is null then
      select user_id into v_new_host
      from public.room_players
      where room_id=p_room_id
      order by joined_at
      limit 1;
    end if;

    update public.rooms set host_id=v_new_host where id=p_room_id;
  end if;

  -- A live match cannot continue with only one connected participant.
  if v_room.status='playing' and v_remaining<=1 then
    update public.rooms
    set status='finished',phase='finished',phase_ends_at=null
    where id=p_room_id;
  end if;
end;
$$;

-- Change an avatar only in the lobby; enforce uniqueness atomically.
create or replace function public.set_player_avatar(
  p_room_id uuid,
  p_avatar text
) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_room_member(p_room_id) then
    raise exception 'You are not in this room.';
  end if;

  if not exists(
    select 1 from public.rooms
    where id=p_room_id and phase='lobby' and status='lobby'
  ) then
    raise exception 'Avatars can only be changed while waiting in the lobby.';
  end if;

  if p_avatar not in (
    '🦊','🦉','🐺','🦁','🐈‍⬛','🦅','🐻','🐉','🐯','🦄','🐸','🐵',
    '🐼','🐨','🦝','🦔','🐙','🦋','🐬','🦜','🦚','🐧','🐮','🐹'
  ) then
    raise exception 'That avatar is not available.';
  end if;

  if exists(
    select 1 from public.room_players
    where room_id=p_room_id
      and user_id<>auth.uid()
      and is_connected
      and last_seen_at>clock_timestamp()-interval '20 seconds'
      and avatar=p_avatar
  ) then
    raise exception 'Another player is already using that avatar.';
  end if;

  update public.room_players
  set avatar=p_avatar,
      is_ready=false,
      last_seen_at=clock_timestamp()
  where room_id=p_room_id and user_id=auth.uid();
end;
$$;

revoke all on function public.create_room(text,text,integer,text,text) from public, anon;
grant execute on function public.create_room(text,text,integer,text,text) to authenticated;

revoke all on function public.leave_game_room(uuid) from public, anon;
grant execute on function public.leave_game_room(uuid) to authenticated;

revoke all on function public.set_player_avatar(uuid,text) from public, anon;
grant execute on function public.set_player_avatar(uuid,text) to authenticated;


-- Preserve the player's chosen avatar when they return to a lobby from Home.
-- If another player has since taken that avatar, allocate the next free one.
create or replace function public.join_room(
  p_code text,
  p_display_name text,
  p_avatar text default '🦊',
  p_password text default null
) returns uuid
language plpgsql
security definer
set search_path = public, auth, extensions
as $$
declare
  v_room public.rooms%rowtype;
  v_uid uuid := auth.uid();
  v_avatar text;
  v_existing boolean := false;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;

  select * into v_room
  from public.rooms
  where code=upper(trim(p_code))
  for update;

  if not found then raise exception 'Room not found.'; end if;

  select exists(
    select 1 from public.room_players
    where room_id=v_room.id and user_id=v_uid
  ) into v_existing;

  if not v_existing and v_room.password_hash is not null
     and crypt(coalesce(p_password,''),v_room.password_hash) <> v_room.password_hash then
    raise exception 'Incorrect room password.';
  end if;

  if v_room.status<>'lobby' then
    if not v_existing then
      raise exception 'The game has already started. Only players who were already in this room can rejoin.';
    end if;

    update public.room_players
    set is_connected=true,last_seen_at=clock_timestamp()
    where room_id=v_room.id and user_id=v_uid;
    return v_room.id;
  end if;

  update public.room_players
  set is_connected=false
  where room_id=v_room.id
    and user_id<>v_uid
    and last_seen_at < clock_timestamp()-interval '20 seconds';

  if (select count(*) from public.room_players
      where room_id=v_room.id and is_connected)>=8 and not v_existing then
    raise exception 'This room is full.';
  end if;

  if v_existing then
    select avatar into v_avatar
    from public.room_players
    where room_id=v_room.id and user_id=v_uid;

    if exists(
      select 1 from public.room_players
      where room_id=v_room.id and user_id<>v_uid
        and is_connected and avatar=v_avatar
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

    update public.room_players
    set display_name=trim(p_display_name),
        avatar=v_avatar,
        is_connected=true,
        last_seen_at=clock_timestamp()
    where room_id=v_room.id and user_id=v_uid;

    return v_room.id;
  end if;

  select pool.avatar into v_avatar
  from unnest(array[
    '🦊','🦉','🐺','🦁','🐈‍⬛','🦅','🐻','🐉','🐯','🦄','🐸','🐵',
    '🐼','🐨','🦝','🦔','🐙','🦋','🐬','🦜','🦚','🐧','🐮','🐹'
  ]::text[]) with ordinality as pool(avatar,ord)
  where not exists(
    select 1 from public.room_players rp
    where rp.room_id=v_room.id and rp.is_connected and rp.avatar=pool.avatar
  )
  order by pool.ord limit 1;

  if v_avatar is null then raise exception 'No unique avatar is available.'; end if;

  insert into public.room_players(
    room_id,user_id,display_name,avatar,is_ready,is_connected,last_seen_at
  ) values (
    v_room.id,v_uid,trim(p_display_name),v_avatar,false,true,clock_timestamp()
  );

  return v_room.id;
end;
$$;

revoke all on function public.join_room(text,text,text,text) from public, anon;
grant execute on function public.join_room(text,text,text,text) to authenticated;
