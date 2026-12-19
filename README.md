# Memory Poker — multiplayer build

This version replaces the local demo lobby with Supabase-backed rooms, player lists,
server-timestamped phases, private draft selections and lock-in. The board reveal,
selection reveal and countdown animations are included.

## Before running

1. In Supabase, open **Authentication → Providers** and enable **Anonymous Sign-Ins**.
   This is required for temporary player identities.
2. In Supabase SQL Editor, run `supabase/multiplayer.sql` once. This is a migration
   on top of the original `schema.sql`; do not rerun the original schema.
3. Ensure your local `.env.local` contains:
   ```
   VITE_SUPABASE_URL=https://YOUR_PROJECT_REF.supabase.co
   VITE_SUPABASE_ANON_KEY=YOUR_PUBLISHABLE_KEY
   ```
4. Install and run:
   ```
   npm install
   npm run dev
   ```

## Multiplayer test

- Open the local site in two separate browsers (or one normal and one private window).
- Create a room in the first browser.
- Copy the five-character room code.
- Join using that code in the second browser.
- Both players click **I'm ready**. The first round starts automatically.
- The 16-card board is shown for 20 seconds, then the 20-second selection phase begins.
- Select two cards and click **Lock in selections**. When every connected player locks in,
  the server advances immediately to the reveal. If time expires, the server fills missing
  choices using the saved last-hovered position where available and random valid positions
  for remaining slots.

## Important implementation notes

- Room creation/joining and phase changes are Supabase RPC calls.
- Room/player/round changes are subscribed to through Supabase Realtime, with a light
  polling fallback.
- Phase deadlines are written by Postgres. Browsers display the remaining time against
  that timestamp and ask the server to advance after the deadline; the server validates
  the deadline and performs the transition.
- Private selections are only readable by their owner before reveal. The server writes
  the public selection summary into `rounds.result` at reveal.
- A heartbeat marks inactive browser sessions offline after 20 seconds. If all browsers
  close during a timed phase, the phase advances when a player reconnects; no always-on
  scheduled worker is configured in this starter.
- Poker hand evaluation, winner scoring, full match history UI, host kick controls and
  Google sign-in remain the next development stage. This build implements the real lobby
  and the timed selection/reveal foundation, not the entire finished game.
- The Netlify site can be public independently of the GitHub repository visibility.
  Review Netlify site access controls before sharing the URL with friends.


## V2.3 round transition fix

Apply `supabase/v2.3-round-transition-fix.sql` in Supabase SQL Editor after the V2 multiplayer migration. This adds a server-owned 10-second reveal deadline and automatic next-round transition. The client retries expired phase transitions so a small browser/database clock difference cannot permanently stall a phase.
