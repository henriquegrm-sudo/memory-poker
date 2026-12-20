-- Memory Poker V2.4
-- Hover fallback, explicit host start, poker round scoring and match reset.
-- Run once after V2.3 migration.

create or replace function public.set_player_ready(p_room_id uuid, p_ready boolean)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not public.is_room_member(p_room_id) then
    raise exception 'You are not in this room.';
  end if;
  if not exists(select 1 from public.rooms where id=p_room_id and phase='lobby') then
    raise exception 'Players can only change ready status in the lobby.';
  end if;
  update public.room_players
  set is_ready=p_ready,is_connected=true,last_seen_at=clock_timestamp()
  where room_id=p_room_id and user_id=auth.uid();
  -- Deliberately do not start automatically. The host starts when the table is ready.
end $$;

-- Return a comparable poker-hand score for two selected board cards + 3 shared cards.
create or replace function public.evaluate_memory_poker_hand(p_cards jsonb)
returns jsonb language plpgsql immutable set search_path=public
as $$
declare
  v_ranks integer[];
  v_suits text[];
  v_counts integer[];
  v_group_ranks integer[];
  v_tiebreak integer[];
  v_category integer := 0;
  v_label text := 'High card';
  v_flush boolean := false;
  v_straight_high integer := 0;
  v_score numeric := 0;
  v_tie_score numeric := 0;
  i integer;
begin
  if jsonb_array_length(p_cards) <> 5 then
    raise exception 'A poker hand must contain exactly five cards.';
  end if;

  select array_agg(case card->>'rank'
           when 'A' then 14 when 'K' then 13 when 'Q' then 12 when 'J' then 11
           else (c->>'rank')::integer end),
         array_agg(card->>'suit')
    into v_ranks,v_suits
  from jsonb_array_elements(p_cards) as cards(card);

  select array_agg(n order by n desc, r desc), array_agg(r order by n desc, r desc)
    into v_counts,v_group_ranks
  from (select rank r,count(*)::integer n from unnest(v_ranks) as u(rank) group by rank) grouped;

  v_flush := (select bool_and(suit=v_suits[1]) from unnest(v_suits) as u(suit));
  if cardinality(v_group_ranks)=5 then
    if v_group_ranks[1]-v_group_ranks[5]=4 then
      v_straight_high := v_group_ranks[1];
    elsif v_group_ranks=ARRAY[14,5,4,3,2] then
      v_straight_high := 5;
    end if;
  end if;

  if v_straight_high>0 and v_flush then v_category:=8; v_label:='Straight flush';
  elsif v_counts[1]=4 then v_category:=7; v_label:='Four of a kind';
  elsif v_counts[1]=3 and v_counts[2]=2 then v_category:=6; v_label:='Full house';
  elsif v_flush then v_category:=5; v_label:='Flush';
  elsif v_straight_high>0 then v_category:=4; v_label:='Straight';
  elsif v_counts[1]=3 then v_category:=3; v_label:='Three of a kind';
  elsif v_counts[1]=2 and v_counts[2]=2 then v_category:=2; v_label:='Two pair';
  elsif v_counts[1]=2 then v_category:=1; v_label:='One pair';
  else v_category:=0; v_label:='High card'; end if;

  if v_category in (8,4) then
    v_tiebreak:=ARRAY[v_straight_high];
  elsif v_category=7 then
    v_tiebreak:=ARRAY[v_group_ranks[1],v_group_ranks[2]];
  elsif v_category=6 then
    v_tiebreak:=ARRAY[v_group_ranks[1],v_group_ranks[2]];
  elsif v_category=5 or v_category=0 then
    select array_agg(rank order by rank desc) into v_tiebreak from unnest(v_ranks) as u(rank);
  elsif v_category=3 then
    select ARRAY[v_group_ranks[1]] || array_agg(rank order by rank desc)
      into v_tiebreak from unnest(v_ranks) as u(rank) where rank<>v_group_ranks[1];
  elsif v_category=2 then
    select ARRAY[v_group_ranks[1],v_group_ranks[2]] || array_agg(rank order by rank desc)
      into v_tiebreak from unnest(v_ranks) as u(rank) where rank<>v_group_ranks[1] and rank<>v_group_ranks[2];
  else
    select ARRAY[v_group_ranks[1]] || array_agg(rank order by rank desc)
      into v_tiebreak from unnest(v_ranks) as u(rank) where rank<>v_group_ranks[1];
  end if;

  -- Fixed five-digit base-15 kicker field keeps every category ordered correctly.
  v_tie_score:=0;
  for i in 1..5 loop
    v_tie_score:=v_tie_score*15+coalesce(v_tiebreak[i],0);
  end loop;
  v_score:=v_category*759375+v_tie_score;
  return jsonb_build_object('score',v_score,'category',v_label);
end $$;

-- Host explicitly starts a ready lobby. After a reveal deadline, any member may
-- advance the match so the next round does not depend on one browser remaining open.
create or replace function public.start_memory_round(p_room_id uuid)
returns uuid language plpgsql security definer set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
  v_round_id uuid;
  v_board jsonb;
  v_shared jsonb;
  v_connected integer;
  v_unready integer;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;

  if v_room.phase='lobby' then
    if v_room.host_id<>auth.uid() then raise exception 'Only the host can start the game.'; end if;
    select count(*),count(*) filter(where not is_ready)
      into v_connected,v_unready
    from public.room_players
    where room_id=p_room_id and is_connected
      and last_seen_at>clock_timestamp()-interval '20 seconds';
    if v_connected<2 then raise exception 'At least two connected players are required.'; end if;
    if v_unready>0 then raise exception 'Everyone must be ready before the host can start.'; end if;
  elsif v_room.phase='reveal' then
    if v_room.phase_ends_at is null or v_room.phase_ends_at>clock_timestamp() then
      raise exception 'The next round is not ready yet.';
    end if;
  else
    raise exception 'A round is already in progress or the match has finished.';
  end if;

  if v_room.current_round>=v_room.round_limit then
    update public.rooms set status='finished',phase='finished',phase_ends_at=null where id=p_room_id;
    return null;
  end if;

  with cards as (
    select jsonb_build_object('rank',r.rank,'suit',s.suit,'red',s.suit in ('♥','♦'),'id',r.rank||s.suit) card,
      row_number() over(order by random()) rn
    from unnest(array['A','K','Q','J','10','9','8','7','6','5','4','3','2']) r(rank)
    cross join unnest(array['♠','♥','♦','♣']) s(suit)
  )
  select jsonb_agg(card order by rn) filter(where rn<=16),
         jsonb_agg(card order by rn) filter(where rn between 17 and 19)
    into v_board,v_shared from cards;

  insert into public.rounds(room_id,round_number,board,shared_cards)
  values(p_room_id,v_room.current_round+1,v_board,v_shared) returning id into v_round_id;
  delete from public.player_selections where round_id in (select id from public.rounds where room_id=p_room_id);
  update public.room_players set is_ready=false where room_id=p_room_id;
  update public.rooms set status='playing',current_round=current_round+1,
    phase='memorize',phase_ends_at=clock_timestamp()+interval '20 seconds'
  where id=p_room_id;
  return v_round_id;
end $$;

-- Finish selection, apply the latest hovered-card fallback, evaluate each five-card
-- hand, award one point to a sole round winner, and begin the 10-second reveal.
create or replace function public.finish_selection_phase(
  p_room_id uuid,
  p_timeout boolean default false
) returns void language plpgsql security definer set search_path=public
as $$
declare
  v_room public.rooms%rowtype;
  v_round_id uuid;
  v_uid uuid;
  v_positions integer[];
  v_last integer;
  v_hand_results jsonb;
  v_top_users uuid[];
  v_top_count integer;
  v_winner uuid;
  v_tied boolean:=false;
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  select * into v_room from public.rooms where id=p_room_id for update;
  if v_room.phase<>'select' then return; end if;
  if not p_timeout and v_room.phase_ends_at>clock_timestamp() then
    if exists(
      select 1 from public.room_players rp
      where rp.room_id=p_room_id and rp.is_connected
        and rp.last_seen_at>clock_timestamp()-interval '20 seconds'
        and not exists(
          select 1 from public.player_selections ps
          join public.rounds r on r.id=ps.round_id
          where r.room_id=p_room_id and r.round_number=v_room.current_round
            and ps.user_id=rp.user_id and ps.submitted_at is not null
        )
    ) then return; end if;
  end if;

  select id into v_round_id from public.rounds
  where room_id=p_room_id and round_number=v_room.current_round;

  for v_uid in
    select user_id from public.room_players
    where room_id=p_room_id and is_connected
      and last_seen_at>clock_timestamp()-interval '20 seconds'
  loop
    select selected_positions,last_hovered_position into v_positions,v_last
    from public.player_selections where round_id=v_round_id and user_id=v_uid;
    if v_positions is null then v_positions:='{}'; end if;

    -- If no card was selected, prefer the latest hovered card. If one was
    -- selected, use the latest hovered card as the second choice when distinct.
    if cardinality(v_positions)<2 and v_last between 1 and 16
       and not (v_last=any(v_positions)) then
      v_positions:=array_append(v_positions,v_last);
    end if;
    while cardinality(v_positions)<2 loop
      select x into v_last from generate_series(1,16) x
      where not (x=any(v_positions)) order by random() limit 1;
      v_positions:=array_append(v_positions,v_last);
    end loop;

    insert into public.player_selections(round_id,user_id,selected_positions,submitted_at,updated_at)
    values(v_round_id,v_uid,v_positions,clock_timestamp(),clock_timestamp())
    on conflict(round_id,user_id) do update
      set selected_positions=excluded.selected_positions,
          submitted_at=coalesce(public.player_selections.submitted_at,clock_timestamp()),
          updated_at=clock_timestamp();
  end loop;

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

  v_top_count:=coalesce(cardinality(v_top_users),0);
  if v_top_count=1 then
    v_winner:=v_top_users[1];
    update public.room_players set points=points+1 where room_id=p_room_id and user_id=v_winner;
  elsif v_top_count>1 then
    v_tied:=true;
  end if;

  update public.rounds r
  set winner_id=v_winner,
      result=jsonb_build_object(
        'selections',(select coalesce(jsonb_agg(jsonb_build_object(
          'user_id',ps.user_id,'positions',ps.selected_positions
        ) order by ps.user_id),'[]'::jsonb) from public.player_selections ps where ps.round_id=v_round_id),
        'hand_results',v_hand_results,
        'winner_id',v_winner,
        'tied',v_tied
      )
  where r.id=v_round_id;

  update public.rooms set phase='reveal',phase_ends_at=clock_timestamp()+interval '10 seconds'
  where id=p_room_id;
end $$;

create or replace function public.reset_memory_match(p_room_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if not public.is_room_member(p_room_id) then raise exception 'You are not in this room.'; end if;
  if not exists(select 1 from public.rooms where id=p_room_id and host_id=auth.uid() and phase='finished') then
    raise exception 'Only the host can restart a finished match.';
  end if;
  delete from public.rounds where room_id=p_room_id;
  update public.room_players set points=0,is_ready=false where room_id=p_room_id;
  update public.rooms set status='lobby',current_round=0,phase='lobby',phase_ends_at=null
  where id=p_room_id;
end $$;

revoke all on function public.set_player_ready(uuid,boolean) from public,anon;
revoke all on function public.evaluate_memory_poker_hand(jsonb) from public,anon,authenticated;
revoke all on function public.start_memory_round(uuid) from public,anon;
revoke all on function public.finish_selection_phase(uuid,boolean) from public,anon,authenticated;
revoke all on function public.reset_memory_match(uuid) from public,anon;
grant execute on function public.set_player_ready(uuid,boolean) to authenticated;
grant execute on function public.start_memory_round(uuid) to authenticated;
grant execute on function public.reset_memory_match(uuid) to authenticated;
