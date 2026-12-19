-- Memory Poker V2.3: resilient phase transitions and automatic next round.
-- Run this once in Supabase SQL Editor after the V2 multiplayer migration.

create or replace function public.start_memory_round(p_room_id uuid)
returns uuid
language plpgsql security definer set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
  v_round_id uuid;
  v_board jsonb;
  v_shared jsonb;
begin
  if not public.is_room_member(p_room_id) then
    raise exception 'You are not in this room.';
  end if;

  select * into v_room from public.rooms where id=p_room_id for update;

  -- The host can start a lobby round. Once the ten-second reveal period has
  -- elapsed, any room member may trigger the automatic next round so the
  -- match does not depend on the host's browser remaining open.
  if v_room.host_id <> auth.uid() and not (
    (v_room.phase='reveal' and v_room.phase_ends_at is not null
      and v_room.phase_ends_at <= clock_timestamp())
    or (
      (select count(*) from public.room_players
       where room_id=p_room_id and is_connected
         and last_seen_at > clock_timestamp()-interval '20 seconds') >= 2
      and not exists(
        select 1 from public.room_players
        where room_id=p_room_id and is_connected
          and last_seen_at > clock_timestamp()-interval '20 seconds'
          and not is_ready
      )
    )
  ) then
    raise exception 'Only the host can start a round, unless everyone is ready or the reveal countdown has ended.';
  end if;

  if v_room.phase not in ('lobby','reveal') then
    raise exception 'A round is already in progress.';
  end if;

  if (select count(*) from public.room_players
      where room_id=p_room_id and is_connected
        and last_seen_at > clock_timestamp()-interval '20 seconds') < 2 then
    raise exception 'At least two connected players are required.';
  end if;

  if v_room.current_round >= v_room.round_limit then
    update public.rooms
      set status='finished',phase='finished',phase_ends_at=null
      where id=p_room_id;
    return null;
  end if;

  with cards as (
    select jsonb_build_object(
        'rank',r.rank,
        'suit',s.suit,
        'red',s.suit in ('♥','♦'),
        'id',r.rank||s.suit
      ) card,
      row_number() over(order by random()) rn
    from unnest(array['A','K','Q','J','10','9','8','7','6','5','4','3','2']) r(rank)
    cross join unnest(array['♠','♥','♦','♣']) s(suit)
  )
  select jsonb_agg(card order by rn) filter(where rn<=16),
         jsonb_agg(card order by rn) filter(where rn between 17 and 19)
    into v_board,v_shared from cards;

  insert into public.rounds(room_id,round_number,board,shared_cards)
  values(p_room_id,v_room.current_round+1,v_board,v_shared)
  returning id into v_round_id;

  delete from public.player_selections
  where round_id in (select id from public.rounds where room_id=p_room_id);

  update public.room_players set is_ready=false where room_id=p_room_id;
  update public.rooms
    set status='playing',
        current_round=current_round+1,
        phase='memorize',
        phase_ends_at=clock_timestamp()+interval '20 seconds'
    where id=p_room_id;

  return v_round_id;
end $$;

create or replace function public.finish_selection_phase(
  p_room_id uuid,
  p_timeout boolean default false
)
returns void
language plpgsql security definer set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
  v_round_id uuid;
  v_uid uuid;
  v_positions integer[];
  v_last integer;
begin
  if not public.is_room_member(p_room_id) then
    raise exception 'You are not in this room.';
  end if;

  select * into v_room from public.rooms where id=p_room_id for update;
  if v_room.phase <> 'select' then return; end if;

  if not p_timeout and v_room.phase_ends_at > clock_timestamp() then
    if exists(
      select 1 from public.room_players rp
      where rp.room_id=p_room_id and rp.is_connected
        and not exists(
          select 1 from public.player_selections ps
          join public.rounds r on r.id=ps.round_id
          where r.room_id=p_room_id
            and r.round_number=v_room.current_round
            and ps.user_id=rp.user_id
            and ps.submitted_at is not null
        )
    ) then return; end if;
  end if;

  select id into v_round_id from public.rounds
  where room_id=p_room_id and round_number=v_room.current_round;

  for v_uid in
    select user_id from public.room_players
    where room_id=p_room_id and is_connected
      and last_seen_at > clock_timestamp()-interval '20 seconds'
  loop
    select selected_positions,last_hovered_position
      into v_positions,v_last
    from public.player_selections
    where round_id=v_round_id and user_id=v_uid;

    if v_positions is null then v_positions := '{}'; end if;
    if cardinality(v_positions)=0 and v_last between 1 and 16 then
      v_positions := array[v_last];
    end if;

    while cardinality(v_positions)<2 loop
      select x into v_last
      from generate_series(1,16) x
      where not (x=any(v_positions))
      order by random() limit 1;
      v_positions := array_append(v_positions,v_last);
    end loop;

    insert into public.player_selections(
      round_id,user_id,selected_positions,submitted_at,updated_at
    ) values (
      v_round_id,v_uid,v_positions,clock_timestamp(),clock_timestamp()
    )
    on conflict(round_id,user_id) do update
      set selected_positions=v_positions,
          submitted_at=coalesce(public.player_selections.submitted_at,clock_timestamp()),
          updated_at=clock_timestamp();
  end loop;

  update public.rounds r
  set result=jsonb_build_object(
    'selections',(
      select coalesce(
        jsonb_agg(
          jsonb_build_object('user_id',ps.user_id,'positions',ps.selected_positions)
          order by ps.user_id
        ),'[]'::jsonb
      )
      from public.player_selections ps where ps.round_id=v_round_id
    )
  )
  where r.id=v_round_id;

  -- The reveal now has a server-owned ten-second deadline.
  update public.rooms
  set phase='reveal',phase_ends_at=clock_timestamp()+interval '10 seconds'
  where id=p_room_id;
end $$;

create or replace function public.advance_room_phase(p_room_id uuid)
returns void
language plpgsql security definer set search_path=public
as $$
declare v_room public.rooms%rowtype;
begin
  if not public.is_room_member(p_room_id) then
    raise exception 'You are not in this room.';
  end if;

  select * into v_room from public.rooms where id=p_room_id for update;
  if v_room.phase_ends_at is null
     or v_room.phase_ends_at > clock_timestamp() then
    return;
  end if;

  if v_room.phase='memorize' then
    update public.rooms
    set phase='select',phase_ends_at=clock_timestamp()+interval '20 seconds'
    where id=p_room_id;
  elsif v_room.phase='select' then
    perform public.finish_selection_phase(p_room_id,true);
  elsif v_room.phase='reveal' then
    -- start_memory_round is idempotently protected by the room row lock and
    -- allows any current member to trigger it after the reveal deadline.
    perform public.start_memory_round(p_room_id);
  end if;
end $$;

revoke all on function public.advance_room_phase(uuid) from public, anon;
grant execute on function public.advance_room_phase(uuid) to authenticated;
revoke all on function public.finish_selection_phase(uuid,boolean) from public, anon, authenticated;
grant execute on function public.start_memory_round(uuid) to authenticated;
