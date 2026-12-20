-- Memory Poker V2.4.11 — host-only waiting-room player management.
-- Apply once in Supabase SQL Editor after V2.4.10.

create or replace function public.host_kick_player(
  p_room_id uuid,
  p_target_user_id uuid
) returns void
language plpgsql
security definer
set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
begin
  select * into v_room
  from public.rooms
  where id=p_room_id
  for update;

  if not found then raise exception 'Room not found.'; end if;
  if v_room.host_id<>auth.uid() then raise exception 'Only the host can kick players.'; end if;
  if v_room.phase<>'lobby' then raise exception 'Players can only be kicked before the game starts.'; end if;
  if p_target_user_id=auth.uid() then raise exception 'You cannot kick yourself.'; end if;
  if not exists(
    select 1 from public.room_players
    where room_id=p_room_id and user_id=p_target_user_id
  ) then raise exception 'That player is no longer in the room.'; end if;

  perform public.remove_room_player_internal(p_room_id,p_target_user_id);
end;
$$;

create or replace function public.host_transfer_room(
  p_room_id uuid,
  p_target_user_id uuid
) returns void
language plpgsql
security definer
set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
begin
  select * into v_room
  from public.rooms
  where id=p_room_id
  for update;

  if not found then raise exception 'Room not found.'; end if;
  if v_room.host_id<>auth.uid() then raise exception 'Only the host can transfer host.'; end if;
  if v_room.phase<>'lobby' then raise exception 'Host transfer is only available before the game starts.'; end if;
  if p_target_user_id=auth.uid() then raise exception 'You are already the host.'; end if;
  if not exists(
    select 1 from public.room_players
    where room_id=p_room_id
      and user_id=p_target_user_id
      and is_connected=true
      and last_seen_at>clock_timestamp()-interval '3 seconds'
  ) then raise exception 'Choose a connected player in this room.'; end if;

  update public.rooms
  set host_id=p_target_user_id
  where id=p_room_id;
end;
$$;

revoke all on function public.host_kick_player(uuid,uuid) from public,anon;
revoke all on function public.host_transfer_room(uuid,uuid) from public,anon;
grant execute on function public.host_kick_player(uuid,uuid) to authenticated;
grant execute on function public.host_transfer_room(uuid,uuid) to authenticated;
