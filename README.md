# CarryBee CRM

An internal merchant relationship CRM for CarryBee Express Ltd., a Bangladesh courier and logistics company and sister concern of US-Bangla Group. Merchants are managed by teams, with WhatsApp as the primary customer channel.

> **Attribution:** Based on wacrm by ArnasDon (MIT). The MIT license is preserved in [`LICENSE`](./LICENSE). Existing inbox, pipelines, broadcasts, automations, encryption, webhook verification, and Supabase/RLS foundations remain part of the codebase.

## Stack

- Next.js 16 App Router, React 19, TypeScript, Tailwind CSS v4
- Supabase Postgres, Auth, Storage, and Row Level Security
- WhatsApp Cloud API
- Vitest
- Self-hosted Inter Variable font (no build-time Google Fonts fetch)

## Current project status

Phase 1 establishes CarryBee branding, the initial organization model, employee roster, and restricted Auth provisioning. The follow-on phases add team-scoped merchant data and workflow features. **Do not store real merchant data in production until Phase 2's RLS scope and tests have been implemented and reviewed.**

The CarryBee foundation migration is `supabase/migrations/061_carrybee_foundation.sql`. Its many-to-many `team_members` model supports employees who serve multiple teams. The private roster is supplied locally as `data/team-roster.local.csv` (or via a path argument) and is ignored by Git; `data/team-roster.example.csv` contains synthetic rows for format reference only. During Phase 1, each employee's legacy wacrm account boundary stays separate; the roster seed does not widen data access before team-scoped RLS is ready.

## Local setup

1. Create a Supabase project and configure email invitations and redirect URLs using [`docs/deploy-carrybee.md`](./docs/deploy-carrybee.md).
2. Install dependencies and configure the env file:

   ```bash
   npm ci
   cp .env.local.example .env.local
   ```

3. Apply Supabase migrations and seed roster records from a trusted environment:

   ```bash
   cp data/team-roster.example.csv data/team-roster.local.csv
   # Replace the synthetic rows with the reviewed private roster before running.
   npx supabase link --project-ref YOUR_PROJECT_REF
   npx supabase db push
   npm run seed:team
   # Or pass a private CSV path: npm run seed:team -- /secure/path/team-roster.csv
   ```

4. Start the development server:

   ```bash
   npm run dev
   ```

   Open <http://localhost:3000>. Public signup is disabled; seeded employees receive a Supabase invitation and set their password through the invite link before signing in.

## Checks

```bash
npm run typecheck
npm run lint
npm test
npm run build
```

## Documentation

- [CarryBee deployment, Supabase configuration, and roster seeding](./docs/deploy-carrybee.md)
- [Multiple WhatsApp Business Accounts](./docs/multi-waba.md)
- [Auth email setup](./docs/auth-emails.md)
- [Public API](./docs/public-api.md)
- [Docker deployment](./docs/docker.md)

## Locale and business defaults

The initial UI locale is English. CarryBee's operational timezone is `Asia/Dhaka`; currency is BDT (৳); the work week is Saturday–Thursday with Friday off; office hours are 10:00–19:00 Bangladesh time. Orange and yellow brand tokens are in one place in `src/app/globals.css` under `html[data-theme="amber"]`.

## License

MIT. See [`LICENSE`](./LICENSE) and retain attribution to the upstream wacrm project when redistributing this adaptation.
