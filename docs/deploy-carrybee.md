# Deploy CarryBee CRM

> **STOP — unsafe for production merchant data.** The Phase 1 team and role model is not enforced on merchant/customer records, contacts, conversations, messages, pipelines, deals, or their child tables. Existing account-level policies do not provide team isolation. Use synthetic/test data only until Phase 2 team-scoped authorization is implemented, reviewed, and behaviorally verified.

CarryBee CRM is an internal adaptation of an MIT-licensed WhatsApp CRM codebase; see [`LICENSE`](../LICENSE) and the README attribution. Supabase is the database and identity provider; the Next.js app can run on Render, Hostinger Node.js, or another supported Node.js host.

## 1. Create and configure Supabase

1. Create a production Supabase project and keep its database in a region approved by CarryBee IT.
2. In **Project Settings → API**, collect the project URL, anon/publishable key, and service-role key.
3. In **Authentication → Providers → Email**, keep email/password enabled, turn **off public sign-ups**, and configure SMTP so invitation and password-reset mail is delivered. Set the minimum password length to 12 and enable upper/lowercase, number, and symbol requirements where the Auth configuration supports them.
4. In **Authentication → URL Configuration**, set the production Site URL and allow the callback paths for the production app and local development, for example:

   ```text
   https://crm.carrybee.com/**
   http://localhost:3000/**
   ```

5. Set the Auth email **Invite user** template to link to `/auth/callback?next=/change-password` on the app domain. Supabase-generated email links must use the configured Site URL; check the final link before inviting the roster.
6. Apply migrations, including the CarryBee foundation:

   ```bash
   npx supabase login
   npx supabase link --project-ref YOUR_PROJECT_REF
   npx supabase db push
   ```

   The migration creates schema and database guards; the roster seeder creates team records. It does **not** deactivate existing profiles at apply time. Unprovisioned legacy users remain active until `--lockdown-unprovisioned` is explicitly run after the roster has been loaded and reviewed. Production must complete that lockdown before go-live. The migration adds a database guard that rejects non-`@carrybee.com` and non-pre-provisioned Auth signups. Keep public sign-up disabled as an additional control.

## 2. Configure the app

Copy `.env.local.example` to `.env.local` for local development, or add the variables to the hosting provider's secret store. Required values:

```env
NEXT_PUBLIC_SUPABASE_URL=https://YOUR_PROJECT.supabase.co
NEXT_PUBLIC_SUPABASE_ANON_KEY=YOUR_SUPABASE_ANON_KEY
SUPABASE_SERVICE_ROLE_KEY=YOUR_SERVER_ONLY_SERVICE_ROLE_KEY
ENCRYPTION_KEY=YOUR_64_CHARACTER_HEX_KEY
META_APP_SECRET=YOUR_META_APP_SECRET
NEXT_PUBLIC_SITE_URL=https://crm.carrybee.com
NEXT_PUBLIC_APP_LOCALE=en
```

Generate the encryption key with:

```bash
node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
```

`SUPABASE_SERVICE_ROLE_KEY` is privileged and must never use a `NEXT_PUBLIC_` prefix or be exposed to the browser. Server-side integrations also require it; the roster seeder uses it only from a trusted local shell. Continue to keep it in server-only environment configuration.

## 3. Seed the employee roster

The real employee roster is private data and is not included in this public repository. `data/team-roster.example.csv` contains synthetic example rows only; do not use it for provisioning. Prepare the reviewed production CSV locally as `data/team-roster.local.csv` (ignored by Git), or supply another private path explicitly. Use columns `team,full_name,email,epid,designation,role`.

Install and run the idempotent seeder from an environment that can reach Supabase:

```bash
npm ci
# Put the reviewed private roster at data/team-roster.local.csv first.
npm run seed:team
# Or use a protected path outside the repository:
npm run seed:team -- /secure/path/team-roster.csv
```

The seeder normalizes email addresses, upserts the pre-provision allow-list by email, creates or reuses Supabase Auth identities through the Auth Admin invite API, synchronizes team memberships and profile data, and marks roster profiles for a mandatory password change. To avoid widening legacy account access before scoped RLS is ready, it deliberately preserves each profile's existing account boundary rather than moving everyone into one shared account. Re-running it updates existing records rather than creating duplicate employees. It sends invitations only for users not already present in Auth. Profiles that were deactivated are not automatically reactivated when they return to the CSV; after review, re-enable an individual with `npm run seed:team -- --reactivate=employee@carrybee.com`. This only sets `is_active = true` and leaves the password-change gate unchanged. If an invitation expires before acceptance, resend it from the Supabase Auth admin interface.

For another roster export:

1. Save the reviewed CSV locally as `data/team-roster.local.csv` (or choose a protected path) with columns `team,full_name,email,epid,designation,role`. Never commit the real roster.
2. Keep one row per team membership; repeated emails merge into one user and preserve multiple memberships.
3. Run the seeder with the default local file or pass its path explicitly, then review the totals against the approved roster before distributing invitations.

## 4. Run and deploy

Local development:

```bash
npm run dev
```

Production build/run:

```bash
npm run build
npm start
```

Use Node.js 22.12 or newer. Set the host port according to your provider. Render/Hostinger deployments should use the same production environment variables as above, apply Supabase migrations before deploying the app, and configure the WhatsApp webhook callback as:

```text
https://crm.carrybee.com/api/whatsapp/webhook
```

Configure the Meta webhook verify token in the app and subscribe the WhatsApp Business Account to the Meta app. Keep `META_APP_SECRET` set so the existing HMAC signature checks remain active. Multi-WABA setup is documented in [multi-waba.md](./multi-waba.md).

## 5. First-login and pilot checklist

- Compare the seeder's user, team, and membership totals against the privately reviewed roster.
- Confirm the approved super-admin identity, EPID, and active status against the private source of truth.
- Verify duplicate team memberships map to one Auth identity and that missing EPIDs remain null.
- Accept an invitation, sign in, and verify access is held at the mandatory password-change screen until a new strong password is chosen.
- Confirm an unprovisioned address and a non-CarryBee address cannot create an account.
- Pilot the deployment with one team before inviting the whole business. Keep the Meta WABA, encryption key, and session timeout settings under change control.

## Current rollout boundary

This foundation establishes organization metadata, the pre-provisioned employee roster, and authentication gates. Team-scoped merchant/conversation RLS and the merchant workflow are Phase 2 and Phase 3 respectively. The Phase 2 shared-account merge must use an explicit, audited bypass for the legacy account-move guard (for example, a transaction-local setting checked by the trigger and set only inside the approved merge migration). Do not loosen the guard before that reviewed migration is ready. Profile-to-account links remain isolated during Phase 1; do not create a shared company account or use this deployment with sensitive production merchant data until scoped RLS has been implemented and tested. See the phase handover notes in the repository's change history.
