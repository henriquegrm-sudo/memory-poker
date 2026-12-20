-- Memory Poker V2.4.6
-- Round progress is displayed client-side. Last-round decision is a room-wide
-- majority vote, persisted per player and evaluated atomically on the server.

alter table public.room_players
  add column if not exists last_round_vote boolean not null default false;

create or replace function public.toggle_last_round_vote(p_room_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_room public.rooms%rowtype;
  v_player_count integer;
  v_vote_count integer;
  v_voted boolean;
  v_threshold integer;
  v_passed boolean := false;
begin
  if not public.is_room_member(p_room_id) then
    raise exception 'You are not in this room.';
  end if;

  select * into v_room
  from public.rooms
  where id=p_room_id
  for update;

  if not found then raise exception 'Room not found.'; end if;
  if v_room.round_limit<>100 then
    raise exception 'Last-round voting is only available in Unlimited mode.';
  end if;
  if v_room.phase not in ('memorize','select','reveal') then
    raise exception 'A match must be in progress.';
  end if;
  if v_room.final_round_number is not null then
    raise exception 'The final round has already been set.';
  end if;

  if not exists (
    select 1 from public.room_players
    where room_id=p_room_id and user_id=auth.uid()
      and is_connected
      and last_seen_at>clock_timestamp()-interval '20 seconds'
  ) then
    raise exception 'You must be connected to vote.';
  end if;

  update public.room_players
  set last_round_vote=not last_round_vote
  where room_id=p_room_id and user_id=auth.uid()
  returning last_round_vote into v_voted;

  select count(*) into v_player_count
  from public.room_players
  where room_id=p_room_id and is_connected
    and last_seen_at>clock_timestamp()-interval '20 seconds';

  select count(*) into v_vote_count
  from public.room_players
  where room_id=p_room_id and is_connected
    and last_seen_at>clock_timestamp()-interval '20 seconds'
    and last_round_vote;

  v_threshold := floor(v_player_count::numeric/2)::integer+1;

  if v_player_count>0 and v_vote_count>=v_threshold then
    update public.rooms
    set final_round_number=current_round+1
    where id=p_room_id and final_round_number is null;
    v_passed := true;
  end if;

  return jsonb_build_object(
    'voted',v_voted,
    'vote_count',v_vote_count,
    'player_count',v_player_count,
    'threshold',v_threshold,
    'passed',v_passed
  );
end;
$$;

-- Votes are cleared when the host restarts a completed match.
create or replace function public.reset_memory_match(p_room_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  if not exists(select 1 from public.rooms where id=p_room_id and host_id=auth.uid() and phase='finished') then
    raise exception 'Only the host can restart a finished match.';
  end if;
  delete from public.rounds where room_id=p_room_id;
  update public.room_players set points=0,is_ready=false,last_round_vote=false where room_id=p_room_id;
  update public.rooms set status='lobby',current_round=0,phase='lobby',phase_ends_at=null,
    final_round_number=null
  where id=p_room_id;
end;
$$;

revoke all on function public.toggle_last_round_vote(uuid) from public,anon;
grant execute on function public.toggle_last_round_vote(uuid) to authenticated;
revoke all on function public.reset_memory_match(uuid) from public,anon;
grant execute on function public.reset_memory_match(uuid) to authenticated;
