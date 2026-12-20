# Memory Poker V2.4 — multiplayer lobby and match results

This release builds on V2.3. It adds a reliable latest-hover fallback, a host-controlled
start after all connected players are ready, poker hand evaluation and round scoring,
a match-complete screen, round-by-round results, and a same-room rematch option.

## Required Supabase migrations

Run these in order in the existing Supabase project (only run each migration once):

1. `supabase/schema.sql` — original database foundation, only if not already applied.
2. `supabase/multiplayer.sql` — multiplayer tables/RPCs, already applied in the previous release.
3. `supabase/v2.3-round-transition-fix.sql` — server reveal deadline and automatic round progression.
4. `supabase/v2.4-lobby-results.sql` — host start, latest-hover fallback, poker evaluation/scoring and rematch reset.

For an existing V2.3 installation, apply **only** `v2.4-lobby-results.sql` now.

## Environment

Create `.env.local` in this project folder (do not commit it):

```env
VITE_SUPABASE_URL=https://YOUR_PROJECT_REF.supabase.co
VITE_SUPABASE_ANON_KEY=YOUR_PUBLISHABLE_KEY
```

Install and run:

```bash
npm install
npm run build
npm run dev
```

## V2.4 gameplay

- New sessions open at the initial create/join screen; the previous room is not automatically restored.
- Players join by room code and mark themselves ready.
- The host must press **Start Game** once all connected players are ready.
- Memorisation is 20 seconds; selection is 20 seconds.
- The latest card entered by the mouse/touch pointer is stored as the timeout fallback candidate. Writes are serialized so an earlier, slower request cannot overwrite a later hover.
- At timeout, the server uses the latest hovered card if it is not already selected. With one selected card, it uses the hovered card as the second choice when distinct; otherwise it randomises a valid remaining card. Duplicate selections are prevented.
- Players can lock two selections. The reveal starts early once every connected player has locked in.
- Reveals last 10 seconds, then the next round starts automatically. After the final round, the match-complete screen shows scores and each round's winner and hand category.
- The host can start a fresh match in the same room. Players remain in the room and ready up again.

## Important notes

- Poker hands are evaluated from each player's two selected board cards plus the three shared cards.
- A sole round winner receives one point. If the best hands tie, the round is recorded as a tie and no player receives a point.
- The client only reads each player's own private draft selection. Public round results are written by the database after selection closes.
- Google sign-in is not yet wired into this release; anonymous sign-in is supported.
- Host kick controls and other final polish remain future work.
- Netlify deployment is separate from GitHub repository visibility. Review Netlify access controls before sharing the live URL.


## V2.4.1 selection-flow update

- Selection phase is now 10 seconds (memorisation remains 20 seconds).
- The latest hovered/touched card is persisted as the timeout fallback candidate.
- At timeout: no picks uses the hover candidate plus one random distinct card, or two random cards if no hover exists; one pick uses a different hover candidate or a random second card; two picks are preserved.
- Clicking a third card replaces the oldest of the two current selections.
- Hover writes are serialised and completed before polling refreshes read the current player's saved draft.
- Players can lock exactly two selections; locked selections cannot be changed.

Apply `supabase/v2.4.1-selection-flow.sql` after the V2.4 migration.


## V2.4.2 evaluator hotfix

If upgrading from V2.4.1, run `supabase/v2.4.2-evaluator-hotfix.sql` once in the Supabase SQL Editor.
This replaces the poker hand evaluator and fixes the undefined `c` alias that caused
`column "c" does not exist` when a selection phase timed out and hand evaluation ran.
No frontend file replacement is required for this specific database error.


## V2.4.3 — room reconnection after refresh

The app now stores the active room id in browser local storage, scoped to the
current Supabase user id. On reload it restores the persisted Supabase session,
looks up that user's saved room, reloads room/round/player/selection state, and
resumes the heartbeat. Explicitly leaving the room clears the saved room id.
If the saved room no longer exists or membership is no longer visible, the app
returns to the initial screen and clears the stale pointer. No SQL migration is
required for this frontend-only change.


## V2.4.4 TypeScript fix

Fixes the Supabase nullable-client narrowing error in the session restoration effect by capturing the client after the null guard.
