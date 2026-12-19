# Memory Poker

A mobile-first browser game starter using React + Vite + Supabase, designed for free-tier deployment on Netlify.

## What's included

- Dark private-club / casino-inspired responsive interface
- Player name and avatar picker
- Room creation/join interface (currently local preview only)
- 4×4 card board and three shared cards
- Basic local phase preview and selection UI
- Supabase client configuration placeholder
- Initial database schema with conservative row-level security

## Important status

This is **the first frontend starter**, not a deployed or finished multiplayer game. Real room creation, Google/anonymous auth, synchronized server timers, private selections, host controls, disconnect recovery, poker evaluation and match history still need to be implemented with secure Supabase RPC/Edge Functions. The current screen includes a local preview and does not connect players across devices.

## 1. Create Supabase project

1. Create a project at https://supabase.com.
2. Open Project Settings → API.
3. Copy the Project URL and publishable/anon key.
4. In SQL Editor, run `supabase/schema.sql`.
5. In Authentication → Providers, enable Google when ready. Configure Google OAuth credentials and the allowed callback URL shown by Supabase.
6. Enable anonymous sign-ins in Authentication settings.

## 2. Run locally

```bash
npm install
cp .env.example .env.local
```

Fill `.env.local` with your Supabase URL and publishable/anon key, then:

```bash
npm run dev
```

## 3. Publish on GitHub and Netlify

1. Create a GitHub repository and push this project.
2. In Netlify, choose Add new site → Import an existing project.
3. Connect GitHub and select the repository.
4. Build command: `npm run build`
5. Publish directory: `dist`
6. Add `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` under Netlify site environment variables.
7. Deploy.

Netlify will provide a free `*.netlify.app` address. A custom domain is optional and normally costs money annually; you can connect one later.

## Security and multiplayer implementation plan

Before inviting real players, implement:
- Server-authoritative room creation and joining, including hashed room passwords
- Host-only start/configure/kick operations
- Presence and heartbeat-based disconnect/reconnect handling
- Server-generated deck and phase deadlines
- Private player selection writes; no read access to other players' selections before reveal
- Timeout fallback based on last-hovered position (or last touched position on mobile)
- Atomic reveal, poker hand evaluation and winner scoring
- Automatic next-round start after 10 seconds
- End-of-match history, maximum 100 rounds

Do not put a Supabase service-role key in frontend environment variables or browser code. Use Edge Functions / secure database functions for privileged operations.
