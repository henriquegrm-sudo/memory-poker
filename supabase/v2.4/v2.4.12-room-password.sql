-- Memory Poker V2.4.12 — host can set/change/remove the room password in lobby.
-- Apply once in Supabase SQL Editor after V2.4.11.

create or replace function public.host_set_room_password(
  p_room_id uuid,
  p_password text
) returns void
language plpgsql
security definer
set search_path=public,extensions
as $$
declare
  v_room public.rooms%rowtype;
  v_password text := coalesce(p_password,'');
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;

  select * into v_room
  from public.rooms
  where id=p_room_id
  for update;

  if not found then
    raise exception 'Room not found.';
  end if;
  if v_room.host_id<>auth.uid() then
    raise exception 'Only the host can change the room password.';
  end if;
  if v_room.phase<>'lobby' then
    raise exception 'The room password can only be changed in the waiting room.';
  end if;
  if char_length(v_password)>64 then
    raise exception 'Password must be 64 characters or fewer.';
  end if;

  update public.rooms
  set password_hash=case
    when btrim(v_password)='' then null
    else crypt(v_password,gen_salt('bf'))
  end
  where id=p_room_id;
end;
$$;

revoke all on function public.host_set_room_password(uuid,text) from public,anon;
grant execute on function public.host_set_room_password(uuid,text) to authenticated;
