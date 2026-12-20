-- Memory Poker V2.4.9 — server-authoritative presence and 90-second cleanup.
-- Apply once in Supabase SQL Editor after V2.4.8.

-- Internal removal helper. This is shared by manual Leave Game and expiry cleanup.
create or replace function public.remove_room_player_internal(
  p_room_id uuid,
  p_user_id uuid
) returns void
language plpgsql
security definer
set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
  v_remaining integer;
  v_member_count integer;
  v_new_host uuid;
begin
  select * into v_room
  from public.rooms
  where id=p_room_id
  for update;
  if not found then return; end if;

  if not exists(
    select 1 from public.room_players
    where room_id=p_room_id and user_id=p_user_id
  ) then return; end if;

  delete from public.player_selections
  where user_id=p_user_id
    and round_id in(select id from public.rounds where room_id=p_room_id);

  update public.rounds r
  set result=case when r.result is null then null else
      jsonb_set(
        jsonb_set(
          r.result,'{selections}',
          coalesce((
            select jsonb_agg(item)
            from jsonb_array_elements(coalesce(r.result->'selections','[]'::jsonb)) item
            where item->>'user_id'<>p_user_id::text
          ),'[]'::jsonb),true
        ),
        '{hand_results}',
        coalesce((
          select jsonb_agg(item)
          from jsonb_array_elements(coalesce(r.result->'hand_results','[]'::jsonb)) item
          where item->>'user_id'<>p_user_id::text
        ),'[]'::jsonb),true
      )
    end,
    winner_id=case when r.winner_id=p_user_id then null else r.winner_id end
  where r.room_id=p_room_id;

  update public.rounds r
  set result=jsonb_set(
        coalesce(r.result,'{}'::jsonb),'{winner_id}',
        case when r.result->>'winner_id'=p_user_id::text then 'null'::jsonb
             else coalesce(r.result->'winner_id','null'::jsonb) end,true
      )
  where r.room_id=p_room_id
    and (r.result->>'winner_id'=p_user_id::text or r.winner_id=p_user_id);

  delete from public.room_players
  where room_id=p_room_id and user_id=p_user_id;

  select count(*) into v_member_count
  from public.room_players where room_id=p_room_id;

  if v_member_count=0 then
    delete from public.rooms where id=p_room_id;
    return;
  end if;

  select count(*) into v_remaining
  from public.room_players
  where room_id=p_room_id and is_connected
    and last_seen_at>clock_timestamp()-interval '20 seconds';

  if v_room.host_id=p_user_id then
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
    update public.rooms set host_id=v_new_host where id=p_room_id;
  end if;

  if v_room.status='playing' and v_remaining<=1 then
    update public.rooms
    set status='finished',phase='finished',phase_ends_at=null
    where id=p_room_id;
  end if;
end;
$$;

revoke all on function public.remove_room_player_internal(uuid,uuid) from public,anon,authenticated;

-- Public manual Leave Game calls the same internal removal used by timeout cleanup.
create or replace function public.leave_game_room(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path=public
as $$
begin
  if auth.uid() is null then raise exception 'Please sign in first.'; end if;
  perform public.remove_room_player_internal(p_room_id,auth.uid());
end;
$$;
revoke all on function public.leave_game_room(uuid) from public,anon;
grant execute on function public.leave_game_room(uuid) to authenticated;

-- Mark inactive players red after 20 seconds and permanently remove after 90.
create or replace function public.cleanup_stale_room_players(p_room_id uuid)
returns integer
language plpgsql
security definer
set search_path=public
as $$
declare
  v_uid uuid;
  v_removed integer:=0;
begin
  update public.room_players
  set is_connected=false
  where room_id=p_room_id
    and is_connected=true
    and last_seen_at<=clock_timestamp()-interval '20 seconds';

  for v_uid in
    select user_id
    from public.room_players
    where room_id=p_room_id
      and last_seen_at<=clock_timestamp()-interval '90 seconds'
    order by joined_at
  loop
    perform public.remove_room_player_internal(p_room_id,v_uid);
    v_removed:=v_removed+1;
  end loop;

  return v_removed;
end;
$$;
revoke all on function public.cleanup_stale_room_players(uuid) from public,anon,authenticated;

-- Heartbeats refresh only the caller. Other players become red after 20s.
-- Expired members are removed by the same helper as the manual Leave Game action.
create or replace function public.heartbeat_room(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path=public
as $$
begin
  if not exists(
    select 1 from public.room_players
    where room_id=p_room_id and user_id=auth.uid()
  ) then
    raise exception 'You are not in this room.';
  end if;

  update public.room_players
  set is_connected=true,last_seen_at=clock_timestamp()
  where room_id=p_room_id and user_id=auth.uid();

  perform public.cleanup_stale_room_players(p_room_id);

  if exists(select 1 from public.rooms where id=p_room_id and phase='select') then
    perform public.finish_selection_phase(p_room_id,false);
  end if;
end;
$$;
revoke all on function public.heartbeat_room(uuid) from public,anon;
grant execute on function public.heartbeat_room(uuid) to authenticated;

-- Return remaining grace time using the database clock.
-- This also runs cleanup, so a player at Home sees the return button disappear
-- when the server-side deadline expires, even if no other client is in the room.
create or replace function public.get_room_return_status(p_room_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=public
as $$
declare
  v_last_seen timestamptz;
  v_connected boolean;
  v_remaining integer;
begin
  perform public.cleanup_stale_room_players(p_room_id);

  select last_seen_at,is_connected
  into v_last_seen,v_connected
  from public.room_players
  where room_id=p_room_id and user_id=auth.uid();

  if not found then
    return jsonb_build_object('member',false,'remaining_seconds',0,'is_connected',false);
  end if;

  v_remaining:=greatest(0,ceil(extract(epoch from (v_last_seen+interval '90 seconds'-clock_timestamp())))::integer);
  return jsonb_build_object(
    'member',true,
    'remaining_seconds',v_remaining,
    'is_connected',v_connected
  );
end;
$$;
revoke all on function public.get_room_return_status(uuid) from public,anon;
grant execute on function public.get_room_return_status(uuid) to authenticated;

create or replace function public.cleanup_all_stale_room_players()
returns integer
language plpgsql
security definer
set search_path=public
as $$
declare
  v_room uuid;
  v_removed integer:=0;
begin
  for v_room in select id from public.rooms loop
    v_removed:=v_removed+public.cleanup_stale_room_players(v_room);
  end loop;
  return v_removed;
end;
$$;
revoke all on function public.cleanup_all_stale_room_players() from public,anon,authenticated;

-- Schedule the cleanup job after defining its target function.
do $$
begin
  begin
    execute 'create extension if not exists pg_cron with schema pg_catalog';
  exception when others then
    raise notice 'pg_cron extension could not be enabled: %',sqlerrm;
  end;

  if exists(select 1 from pg_extension where extname='pg_cron') then
    begin
      execute 'select cron.unschedule(jobid) from cron.job where jobname = ''memory-poker-offline-player-cleanup''';
      execute $job$
        select cron.schedule(
          'memory-poker-offline-player-cleanup',
          '* * * * *',
          'select public.cleanup_all_stale_room_players()'
        )
      $job$;
    exception when others then
      raise notice 'Could not schedule pg_cron cleanup: %',sqlerrm;
    end;
  end if;
end;
$$;
