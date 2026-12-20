-- Memory Poker V2.4.1
-- Selection phase is 10 seconds. Timeout resolution prefers each player's
-- most recently hovered/touched card, then randomises only missing slots.
-- Run once after the V2.4 migration.

create or replace function public.finish_selection_phase(
  p_room_id uuid,
  p_timeout boolean default false
) returns void
language plpgsql security definer set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
  v_round_id uuid;
  v_uid uuid;
  v_positions integer[];
  v_last integer;
  v_random integer;
  v_hand_results jsonb;
  v_top_users uuid[];
  v_top_count integer;
  v_winner uuid;
  v_tied boolean := false;
begin
  if not public.is_room_member(p_room_id) then
    raise exception 'You are not in this room.';
  end if;

  select * into v_room from public.rooms where id=p_room_id for update;
  if v_room.phase <> 'select' then return; end if;

  -- Before the deadline, finish early only after every active player is locked.
  if not p_timeout and v_room.phase_ends_at > clock_timestamp() then
    if exists (
      select 1
      from public.room_players rp
      where rp.room_id=p_room_id
        and rp.is_connected
        and rp.last_seen_at > clock_timestamp()-interval '20 seconds'
        and not exists (
          select 1
          from public.player_selections ps
          join public.rounds r on r.id=ps.round_id
          where r.room_id=p_room_id
            and r.round_number=v_room.current_round
            and ps.user_id=rp.user_id
            and ps.submitted_at is not null
        )
    ) then
      return;
    end if;
  end if;

  select id into v_round_id
  from public.rounds
  where room_id=p_room_id and round_number=v_room.current_round;

  -- Resolve each connected player's two positions.
  for v_uid in
    select user_id
    from public.room_players
    where room_id=p_room_id
      and is_connected
      and last_seen_at > clock_timestamp()-interval '20 seconds'
  loop
    v_positions := null;
    v_last := null;
    select selected_positions,last_hovered_position
      into v_positions,v_last
    from public.player_selections
    where round_id=v_round_id and user_id=v_uid;

    v_positions := coalesce(v_positions,'{}'::integer[]);

    -- 0 clicked cards: use the latest hover as slot one, if available.
    if cardinality(v_positions)=0 then
      if v_last between 1 and 16 then
        v_positions := array[v_last];
      end if;
    -- 1 clicked card: use the latest different hover as slot two, if available.
    elsif cardinality(v_positions)=1 then
      if v_last between 1 and 16 and v_last <> v_positions[1] then
        v_positions := array_append(v_positions,v_last);
      end if;
    end if;

    -- Randomise only slots still missing. Never duplicate a chosen position.
    while cardinality(v_positions)<2 loop
      select position into v_random
      from generate_series(1,16) as candidates(position)
      where not (position=any(v_positions))
      order by random()
      limit 1;
      v_positions := array_append(v_positions,v_random);
    end loop;

    insert into public.player_selections(
      round_id,user_id,selected_positions,submitted_at,updated_at
    ) values (
      v_round_id,v_uid,v_positions,clock_timestamp(),clock_timestamp()
    )
    on conflict(round_id,user_id) do update
      set selected_positions=excluded.selected_positions,
          submitted_at=coalesce(public.player_selections.submitted_at,clock_timestamp()),
          updated_at=clock_timestamp();
  end loop;

  -- Evaluate each player's two chosen board cards plus the three shared cards.
  with evaluated as materialized (
    select ps.user_id,
      public.evaluate_memory_poker_hand(jsonb_build_array(
        r.board->(ps.selected_positions[1]-1),
        r.board->(ps.selected_positions[2]-1),
        r.shared_cards->0,r.shared_cards->1,r.shared_cards->2
      )) hand
    from public.player_selections ps
    join public.rounds r on r.id=ps.round_id
    where ps.round_id=v_round_id and cardinality(ps.selected_positions)=2
  ), ranked as (
    select user_id,hand,(hand->>'score')::numeric score,
      dense_rank() over(order by (hand->>'score')::numeric desc) place
    from evaluated
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'user_id',user_id,'category',hand->>'category','score',score
         ) order by score desc,user_id),'[]'::jsonb),
         array_agg(user_id order by user_id) filter(where place=1)
    into v_hand_results,v_top_users
  from ranked;

  v_top_count := coalesce(cardinality(v_top_users),0);
  if v_top_count=1 then
    v_winner := v_top_users[1];
    update public.room_players
      set points=points+1
      where room_id=p_room_id and user_id=v_winner;
  elsif v_top_count>1 then
    v_tied := true;
  end if;

  update public.rounds r
  set winner_id=v_winner,
      result=jsonb_build_object(
        'selections',(
          select coalesce(jsonb_agg(jsonb_build_object(
            'user_id',ps.user_id,'positions',ps.selected_positions
          ) order by ps.user_id),'[]'::jsonb)
          from public.player_selections ps where ps.round_id=v_round_id
        ),
        'hand_results',v_hand_results,
        'winner_id',v_winner,
        'tied',v_tied
      )
  where r.id=v_round_id;

  update public.rooms
  set phase='reveal',phase_ends_at=clock_timestamp()+interval '10 seconds'
  where id=p_room_id;
end $$;

create or replace function public.advance_room_phase(p_room_id uuid)
returns void
language plpgsql security definer set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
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
    set phase='select',phase_ends_at=clock_timestamp()+interval '10 seconds'
    where id=p_room_id;
  elsif v_room.phase='select' then
    perform public.finish_selection_phase(p_room_id,true);
  elsif v_room.phase='reveal' then
    perform public.start_memory_round(p_room_id);
  end if;
end $$;

revoke all on function public.finish_selection_phase(uuid,boolean) from public,anon,authenticated;
revoke all on function public.advance_room_phase(uuid) from public,anon;
grant execute on function public.advance_room_phase(uuid) to authenticated;
