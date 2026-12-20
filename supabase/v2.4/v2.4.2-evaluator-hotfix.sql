-- Memory Poker V2.4.2 hotfix
-- Fixes the "column c does not exist" error in poker hand evaluation.
-- The old evaluator referenced c->>'rank' even though the JSON card
-- element is named card. This error aborted selection resolution at timeout.

create or replace function public.evaluate_memory_poker_hand(p_cards jsonb)
returns jsonb
language plpgsql
immutable
set search_path=public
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

  select
    array_agg(
      case card->>'rank'
        when 'A' then 14
        when 'K' then 13
        when 'Q' then 12
        when 'J' then 11
        else (card->>'rank')::integer
      end
    ),
    array_agg(card->>'suit')
  into v_ranks, v_suits
  from jsonb_array_elements(p_cards) as cards(card);

  select
    array_agg(n order by n desc, r desc),
    array_agg(r order by n desc, r desc)
  into v_counts, v_group_ranks
  from (
    select rank r, count(*)::integer n
    from unnest(v_ranks) as u(rank)
    group by rank
  ) grouped;

  v_flush := (
    select bool_and(suit = v_suits[1])
    from unnest(v_suits) as u(suit)
  );

  if cardinality(v_group_ranks) = 5 then
    if v_group_ranks[1] - v_group_ranks[5] = 4 then
      v_straight_high := v_group_ranks[1];
    elsif v_group_ranks = ARRAY[14,5,4,3,2] then
      v_straight_high := 5;
    end if;
  end if;

  if v_straight_high > 0 and v_flush then
    v_category := 8; v_label := 'Straight flush';
  elsif v_counts[1] = 4 then
    v_category := 7; v_label := 'Four of a kind';
  elsif v_counts[1] = 3 and v_counts[2] = 2 then
    v_category := 6; v_label := 'Full house';
  elsif v_flush then
    v_category := 5; v_label := 'Flush';
  elsif v_straight_high > 0 then
    v_category := 4; v_label := 'Straight';
  elsif v_counts[1] = 3 then
    v_category := 3; v_label := 'Three of a kind';
  elsif v_counts[1] = 2 and v_counts[2] = 2 then
    v_category := 2; v_label := 'Two pair';
  elsif v_counts[1] = 2 then
    v_category := 1; v_label := 'One pair';
  else
    v_category := 0; v_label := 'High card';
  end if;

  if v_category in (8,4) then
    v_tiebreak := ARRAY[v_straight_high];
  elsif v_category = 7 then
    v_tiebreak := ARRAY[v_group_ranks[1],v_group_ranks[2]];
  elsif v_category = 6 then
    v_tiebreak := ARRAY[v_group_ranks[1],v_group_ranks[2]];
  elsif v_category = 5 or v_category = 0 then
    select array_agg(rank order by rank desc)
    into v_tiebreak
    from unnest(v_ranks) as u(rank);
  elsif v_category = 3 then
    select ARRAY[v_group_ranks[1]] || array_agg(rank order by rank desc)
    into v_tiebreak
    from unnest(v_ranks) as u(rank)
    where rank <> v_group_ranks[1];
  elsif v_category = 2 then
    select ARRAY[v_group_ranks[1],v_group_ranks[2]] || array_agg(rank order by rank desc)
    into v_tiebreak
    from unnest(v_ranks) as u(rank)
    where rank <> v_group_ranks[1] and rank <> v_group_ranks[2];
  else
    select ARRAY[v_group_ranks[1]] || array_agg(rank order by rank desc)
    into v_tiebreak
    from unnest(v_ranks) as u(rank)
    where rank <> v_group_ranks[1];
  end if;

  v_tie_score := 0;
  for i in 1..5 loop
    v_tie_score := v_tie_score * 15 + coalesce(v_tiebreak[i],0);
  end loop;

  v_score := v_category * 759375 + v_tie_score;
  return jsonb_build_object('score',v_score,'category',v_label);
end $$;
