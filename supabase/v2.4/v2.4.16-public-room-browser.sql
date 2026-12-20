-- Memory Poker V2.4.16 — public waiting-room directory.
-- Apply once in Supabase SQL Editor after V2.4.10 and V2.4.12.
-- Returns only waiting rooms with at least one recently connected player.
-- Password hashes are never exposed; only a boolean is returned.

create or replace function public.list_waiting_rooms()
returns table(
  room_id uuid,
  room_code text,
  room_name text,
  password_protected boolean,
  player_count integer
)
language plpgsql
security definer
set search_path=public
as $$
declare
  v_room_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;

  -- Expire stale presence before building the directory. The existing
  -- 90-second grace period remains in place for temporary disconnects.
  for v_room_id in
    select r.id
    from public.rooms r
    where r.status='lobby' and r.phase='lobby'
  loop
    perform public.cleanup_stale_room_players(v_room_id);
  end loop;

  return query
  select
    r.id,
    r.code,
    r.room_name,
    (r.password_hash is not null),
    count(rp.user_id)::integer
  from public.rooms r
  join public.room_players rp on rp.room_id=r.id
  where r.status='lobby'
    and r.phase='lobby'
    and rp.is_connected=true
    and rp.last_seen_at > clock_timestamp()-interval '3 seconds'
  group by r.id,r.code,r.room_name,r.password_hash,r.created_at
  having count(rp.user_id)>0
  order by r.created_at desc;
end;
$$;

revoke all on function public.list_waiting_rooms() from public,anon;
grant execute on function public.list_waiting_rooms() to authenticated;
