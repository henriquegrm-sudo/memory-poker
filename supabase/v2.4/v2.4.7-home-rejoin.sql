-- Memory Poker V2.4.7
-- Players always land on Home after refreshing the app. Existing room members
-- can explicitly rejoin by entering their room code, including during a match
-- or on the results screen. New players may only join a room while it is in lobby.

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
  if v_uid is null then
    raise exception 'Please sign in first.';
  end if;

  select * into v_room
  from public.rooms
  where code=upper(trim(p_code))
  for update;

  if not found then
    raise exception 'Room not found.';
  end if;

  select exists(
    select 1 from public.room_players
    where room_id=v_room.id and user_id=v_uid
  ) into v_existing;

  -- Existing members returning after a refresh/relogin do not need to
  -- re-enter the room password. New players still must provide it.
  if not v_existing and v_room.password_hash is not null
     and crypt(coalesce(p_password,''),v_room.password_hash) <> v_room.password_hash then
    raise exception 'Incorrect room password.';
  end if;

  -- During or after a match, only a player who already belongs to the room
  -- may rejoin. This prevents late entrants from joining an active game.
  if v_room.status<>'lobby' then
    if not v_existing then
      raise exception 'The game has already started. Only players who were already in this room can rejoin.';
    end if;

    update public.room_players
    set is_connected=true,
        last_seen_at=clock_timestamp()
    where room_id=v_room.id and user_id=v_uid;

    return v_room.id;
  end if;

  -- Lobby join / lobby reconnect.
  update public.room_players
  set is_connected=false
  where room_id=v_room.id
    and user_id<>v_uid
    and last_seen_at < clock_timestamp()-interval '20 seconds';

  if (select count(*) from public.room_players where room_id=v_room.id and is_connected)>=8
     and not v_existing then
    raise exception 'This room is full.';
  end if;

  select avatar into v_avatar
  from public.room_players
  where room_id=v_room.id and user_id=v_uid;

  if v_avatar is null or exists(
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
    order by pool.ord
    limit 1;
  end if;

  if v_avatar is null then
    raise exception 'No unique avatar is available.';
  end if;

  insert into public.room_players(
    room_id,user_id,display_name,avatar,is_ready,is_connected,last_seen_at
  ) values (
    v_room.id,v_uid,trim(p_display_name),v_avatar,false,true,clock_timestamp()
  )
  on conflict(room_id,user_id) do update
    set display_name=excluded.display_name,
        avatar=excluded.avatar,
        is_connected=true,
        is_ready=false,
        last_seen_at=clock_timestamp();

  return v_room.id;
end;
$$;

revoke all on function public.join_room(text,text,text,text) from public, anon;
grant execute on function public.join_room(text,text,text,text) to authenticated;
