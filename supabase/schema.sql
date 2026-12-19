-- Memory Poker database foundation.
-- Apply in Supabase SQL Editor. Do not expose service_role keys in the browser.
create extension if not exists pgcrypto;

create table if not exists public.rooms (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  host_id uuid not null references auth.users(id) on delete cascade,
  password_hash text,
  status text not null default 'lobby' check (status in ('lobby','playing','finished')),
  round_limit integer not null default 10 check (round_limit in (5,10,15,30,100)),
  current_round integer not null default 0,
  phase text not null default 'lobby' check (phase in ('lobby','memorize','select','reveal','finished')),
  phase_ends_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.room_players (
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 18),
  avatar text not null default '🦊',
  points integer not null default 0,
  is_ready boolean not null default false,
  is_connected boolean not null default true,
  joined_at timestamptz not null default now(),
  primary key (room_id, user_id)
);

create table if not exists public.rounds (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  round_number integer not null,
  board jsonb not null,
  shared_cards jsonb not null,
  winner_id uuid references auth.users(id),
  result jsonb,
  created_at timestamptz not null default now(),
  unique (room_id, round_number)
);

-- Private selections are deliberately isolated from public room/player state.
create table if not exists public.player_selections (
  round_id uuid not null references public.rounds(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  selected_positions integer[] not null default '{}',
  last_hovered_position integer,
  submitted_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (round_id, user_id),
  check (cardinality(selected_positions) <= 2)
);

alter table public.rooms enable row level security;
alter table public.room_players enable row level security;
alter table public.rounds enable row level security;
alter table public.player_selections enable row level security;

-- Initial policies are intentionally conservative. Add controlled RPCs for room
-- creation/join, host actions, phase transitions, selection writes and reveal.
-- Never add a SELECT policy allowing players to read other users' selections.
create policy "room members can view their rooms" on public.rooms
for select to authenticated
using (exists (
  select 1 from public.room_players rp
  where rp.room_id = rooms.id and rp.user_id = auth.uid()
));

create policy "room members can view player list" on public.room_players
for select to authenticated
using (exists (
  select 1 from public.room_players mine
  where mine.room_id = room_players.room_id and mine.user_id = auth.uid()
));

create policy "room members can view round history" on public.rounds
for select to authenticated
using (exists (
  select 1 from public.room_players rp
  where rp.room_id = rounds.room_id and rp.user_id = auth.uid()
));

-- No client-facing SELECT policy for player_selections. A secure RPC/Edge
-- Function must validate membership and phase, then reveal selections only
-- after the server-controlled selection deadline.
