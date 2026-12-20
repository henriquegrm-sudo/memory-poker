-- Memory Poker V2.4.17 — unique player names within each room.
-- Apply once in Supabase SQL Editor after the V2.4.16 migration.
-- Names are made unique atomically by locking the room row during join.
-- Examples: Alex, Alex 2, Alex 3. The 18-character display-name limit is preserved.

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
  v_base_name text;
  v_display_name text;
  v_candidate text;
  v_suffix integer := 2;
begin
  if v_uid is null then raise exception 'Please sign in first.'; end if;

  v_base_name := trim(coalesce(p_display_name,''));
  if char_length(v_base_name) not between 1 and 18 then
    raise exception 'Name must be 1–18 characters.';
  end if;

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

  -- Allocate a case-insensitively unique display name inside this room.
  -- Existing membership is excluded so a player can reclaim their own name.
  v_display_name := v_base_name;
  while exists(
    select 1 from public.room_players rp
    where rp.room_id=v_room.id
      and rp.user_id<>v_uid
      and lower(rp.display_name)=lower(v_display_name)
  ) loop
    v_candidate := left(v_base_name, greatest(1,18-char_length(' '||v_suffix))) || ' ' || v_suffix;
    v_display_name := v_candidate;
    v_suffix := v_suffix+1;
  end loop;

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
    set display_name=v_display_name,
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
    v_room.id,v_uid,v_display_name,v_avatar,false,true,clock_timestamp()
  );

  return v_room.id;
end;
$$;

revoke all on function public.join_room(text,text,text,text) from public, anon;
grant execute on function public.join_room(text,text,text,text) to authenticated;
