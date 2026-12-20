# Memory Poker V2.4.5 — multiplayer refinements and host-called final round

This release builds on V2.3. It adds a reliable latest-hover fallback, a host-controlled
start after all connected players are ready, poker hand evaluation and round scoring,
a match-complete screen, round-by-round results, and a same-room rematch option.

## Required Supabase migrations

Run these in order in the existing Supabase project (only run each migration once):

1. `supabase/schema.sql` — original database foundation, only if not already applied.
2. `supabase/multiplayer.sql` — multiplayer tables/RPCs, already applied in the previous release.
3. `supabase/v2.3-round-transition-fix.sql` — server reveal deadline and automatic round progression.
4. `supabase/v2.4-lobby-results.sql` — host start, latest-hover fallback, poker evaluation/scoring and rematch reset.

For an existing V2.4.4 installation, apply **only** `v2.4.5-features.sql` now. This migration adds unique room avatars, ends a room when one connected player remains, and supports the host calling the final round in Unlimited mode.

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
- Memorisation is 20 seconds; selection is 10 seconds.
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

## V2.4.5 additions

- Room-code digits are red to distinguish them from letters.
- The avatar picker has 24 options. A new room uses the avatar selected by its creator; a joining player is assigned the first available unique avatar. Existing members retain their avatar on reconnect.
- During reveal, each selected board card displays the selecting player's avatar. These markers disappear when the next round begins.
- If a player leaves and only one connected player remains, the room ends and the remaining player sees the end-game screen. Players who leave during an active match are retained as disconnected so their score remains in the final standings.
- In Unlimited mode, the host can click **Play Last Round** during a match. The next round is marked as the final round and the room displays an announcement to everyone. The match ends after that round's reveal.


## V2.4.6 — Round counter and majority last-round vote

1. Copy your existing `.env.local` file from V2.4.5 into this folder.
2. Run `npm install` and `npm run build`.
3. In Supabase SQL Editor, run `supabase/v2.4.6-majority-last-round.sql` once.
4. Test in an Unlimited room with 2, 3, and 4 players:
   - Every player sees the round counter beneath the timer.
   - Every player can vote and remove their own vote.
   - A vote marker appears beside each voter's name.
   - The threshold is `floor(connected players / 2) + 1`.
   - When the threshold is reached, everyone sees the final-round announcement.
   - The following round is the final round.


## V2.4.7 — Home entry, round history and winner reveal

- App refresh restores the anonymous/authenticated identity and always opens the Home screen. If the player has not explicitly left their previous room, Home shows a **Return to Game Room** button. Clicking it restores the current phase, round, selections, avatar and host role. The button disappears after the player explicitly chooses Leave (or the saved room no longer exists).
- Results history displays each round's three shared cards, each player's selected two board cards, hand category and score. These details are read from the existing persisted `rounds.board`, `rounds.shared_cards`, and `rounds.result` fields; no database migration is needed.
- During reveal, the winner's two selected cards animate beside the three shared cards as a five-card winning combination. Winning cards and the winner's player row receive a gold highlight.
- Tied rounds show a no-sole-winner message.

Install/update: copy `.env.local` from your existing project, then run `npm install` and `npm run build`. Run `supabase/v2.4.7-home-rejoin.sql` once in Supabase SQL Editor. This updates `join_room` so existing players can explicitly rejoin an active or finished room from Home using the room code; new players still cannot join after a match starts.


### V2.4.7 home / return correction

- A refresh or relogin always opens Home first.
- If the player has not explicitly left their previous room, Home displays **Return to Game Room**.
- Clicking it reconnects to the saved room and restores the existing game state.
- Explicitly choosing **Leave** clears the saved room pointer and hides the return button.
- Existing members can return to password-protected rooms without entering the room password again.


## V2.4.8 — Room management

1. Copy `.env.local` from V2.4.7 into this folder.
2. Run `npm install` and `npm run build`.
3. In Supabase SQL Editor, run `supabase/v2.4.8-room-management.sql` once.

Changes:
- The in-room Home action returns to Home without removing room membership.
- Home shows both **Return to Game Room** and **Leave Game** while a saved membership exists.
- **Leave Game** permanently removes the player, their active selections and vote, updates stored round summaries, transfers host if needed, and ends a live game if only one connected player remains.
- Room creation now asks for a room name and optional password. Passwords are stored as bcrypt hashes.
- Display name remains on Home. Avatar selection is moved into the waiting room and is unique per connected player.

- Returning to a lobby preserves the player's current avatar and readiness; if that avatar was taken while they were away, the server assigns the next available unique avatar.


## V2.4.15 — Presence and automatic room cleanup

1. Copy `.env.local` from V2.4.8 into this folder.
2. Run `npm install` and `npm run build`.
3. In Supabase SQL Editor, run `supabase/v2.4.15-presence-cleanup.sql` once.

Presence rules:
- Green dot: heartbeat received within the last 20 seconds.
- Red dot: no heartbeat for 20 seconds; player remains recoverable.
- Each player's return deadline is `last_seen_at + 90 seconds`, calculated using the database clock.
- The Home screen polls `get_room_return_status` and displays that player's remaining grace period.
- At expiry, the server removes the player using the same internal removal routine as manual **Leave Game**, including vote/selection cleanup, host transfer and one-player game-end handling.
- A pg_cron job is scheduled as a server-side fallback when the extension is available. Room heartbeats and the Home status poll also trigger cleanup.


## V2.4.15 presence timing

Offline players are marked disconnected after 3 seconds without a server heartbeat. The client heartbeat interval is 1 second to support this shorter threshold. The existing 90-second return window and automatic removal behavior are unchanged. Apply `supabase/v2.4.15-presence-cleanup.sql` in the Supabase SQL Editor.


## V2.4.15 — waiting-room host management

In the waiting room, the host can select another player's name to reveal two actions:
- **Transfer host** assigns the host role to that connected player.
- **Kick player** removes that player from the room using the same server-side removal routine as Leave Game.

Both actions are restricted and validated on the server to the lobby phase. They are unavailable after the match starts. Apply `supabase/v2.4.15-host-management.sql` in the Supabase SQL Editor after the previous migrations.


## V2.4.15 — waiting-room password management

The host can set, replace, or remove the room password while the room is in the waiting-room lobby. The password is stored as a salted hash; it is never read back into the client. Leave the field blank and save to remove the password. The editor is not shown after the game starts. Apply `supabase/v2.4.15-room-password.sql` in Supabase SQL Editor.


## V2.4.15 — visual effects

- Final three seconds of the selection phase: subtle pulsing red screen tint and edge glow.
- Reveal phase: a two-second teal WINNER announcement for the round winner only.
- Ties: a two-second neutral TIE announcement for all players.
- Visual effects can be toggled on/off independently per browser using the ✧ control in the top bar; the preference is saved locally.
- Reduced-motion preferences disable the animations and retain restrained static treatments.
- No game rules, scoring, or server timing changed.


## V2.4.15 hotfix

Fixed TypeScript declaration-order error in the reveal announcement effect by deriving the winner ID inside the effect. No gameplay or visual behaviour changed.


## V2.4.15 — match finale celebration

At match completion, visual-effects-enabled players receive a short personal finale:
- Unique match leader: gold CHAMPION celebration with falling confetti.
- Player not in the lead: subdued DEFEAT screen with an encouraging next-game message.
- Multiple players tied for top score: teal MATCH DRAW screen for everyone.

The finale lasts about four seconds, is shown only when visual effects are enabled, and respects reduced-motion preferences. No game rules, scores, or server logic changed.


## V2.5.1 — Public waiting-room browser

The home screen now lists publicly discoverable waiting rooms with room name, password protection status, and connected player count. Selecting an open room joins immediately; selecting a protected room prompts for its password. The directory refreshes automatically every five seconds and excludes games that have started or finished.

Apply `supabase/v2.5.7-public-room-browser.sql` in the Supabase SQL Editor after the existing V2.4.10 and V2.4.12 migrations. This adds the `list_waiting_rooms()` RPC. It returns only waiting-room metadata and a password-protected boolean; password hashes are never returned. Existing 90-second disconnected-player cleanup is preserved.


## V2.5.1 audio
Original procedural ambient music and sound effects are generated locally with the Web Audio API. Music and effects have independent volume sliders and a master mute control. No audio files, external services, or copyrighted recordings are used.


## Supabase migration file organisation
All versioned V2.4.x SQL files are grouped under `supabase/v2.4/`. Core schema and shared SQL files remain directly under `supabase/`.


### Music tracks (V2.5.7)
- `public/audio/waiting-room.wav` — waiting-room music.
- `public/audio/gameplay.wav` — in-game music.
- Both tracks loop automatically and crossfade when moving between the waiting room and gameplay. Existing sound-effect controls remain separate.


### Audio updates (V2.5.7)
- Waiting-room music also plays on the homepage.
- Master mute/unmute and volume changes apply immediately; scene changes retain a short music crossfade.
- Default music and sound-effects volumes are both 20% for new browser settings.
- Sound effects use the Web Audio API and remain on their own volume channel.


### Sound-effects balance (V2.5.7)
- Default sound-effects volume is now 60%, while default music volume remains 20%.
- Existing browser profiles using the previous 20% default for sound effects are migrated to 60%; other manually selected SFX levels are preserved.


### Sound-effects loudness (V2.5.7)
- Increased the generated sound-effect note amplitudes by 4x.
- Added a dynamics compressor and output gain stage to keep effects prominent while reducing the risk of clipping when multiple notes overlap.
- The sound-effects volume slider remains independently adjustable; its default remains 60%.


### Audio updates (V2.5.7)
- Default music and sound-effects volumes are both 20% for new settings.
- Previous 60%/65% default SFX values migrate back to 20%; other custom SFX levels are preserved.
- Selection countdown sound pulses on each of the final three one-second ticks, matching the red warning pulse.
- Added a distinct three-note all-players-ready confirmation for the host.


### Audio and readiness fixes (V2.5.7)
- Fixed TypeScript declaration order for the host all-ready notification effect.
- Replaced the soft winner chime with a brighter layered brass/trumpet-style fanfare.
- Added a distinct rising sound for all players when the last-round vote reaches its required majority.
- Default music and SFX volumes remain 20%.
