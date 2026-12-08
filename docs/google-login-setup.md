# Google sign-in + roster setup (CarryBee CRM)

Google Workspace sign-in is the only login path for CarryBee CRM by
default. Access is roster-gated: an account is only created when the
email is **@carrybee.com**, **verified by Google**, and **present in the
provision list** (`carrybee_user_provisions`, maintained through
Settings → Roster). There are no passwords and no invites for new users.

The `hd=carrybee.com` hint passed to Google is a UI hint in the account
chooser only — authorization is enforced by the database guard
(`handle_new_user`, migration `067`), never by that claim.

## 1. Google Cloud console (IT admin)

1. Pick or create a Google Cloud project for CarryBee.
2. **OAuth consent screen**
   - **Internal** — recommended if the CRM lives in the CarryBee
     Workspace org: only `@carrybee.com` accounts can even see the
     consent screen. No verification needed.
   - **External** — only if Internal is impossible (personal-account
     testing). Publishing is unnecessary; the database guard still
     rejects every non-roster address. Add yourself as a test user.
3. **Credentials → Create credentials → OAuth client ID → Web
   application**
   - **Authorized redirect URIs** — add exactly:

     ```
     https://omhcetzbeluvuorxyvby.supabase.co/auth/v1/callback
     ```

     (`https://<project-ref>.supabase.co/auth/v1/callback` — this is the
     Supabase Auth endpoint, **not** your app URL. The app's
     `/auth/callback` is reached *through* it.)
   - **Authorized JavaScript origins** are not required for the
     redirect flow.
4. Save the **Client ID** and **Client secret**.

## 2. Supabase dashboard (Auth → Providers → Google)

1. Enable the **Google** provider; paste the Client ID and Client secret.
2. **Auth → URL Configuration**
   - **Site URL** = the production app URL
     (`https://whats-app-crm-ashy.vercel.app` today).
   - **Redirect URLs** — allow every origin users sign in from:
     `https://whats-app-crm-ashy.vercel.app/auth/callback`,
     `https://<project-ref>.supabase.co/auth/v1/callback` (already
     implied), and for local development
     `http://localhost:3000/auth/callback`.
3. **Auth → Sign In / Providers → Email** — the email/password provider
   can stay enabled (the app hides the form); **disable signup is
   different**: `disable_signup` must be **false** for Google to create
   new users on first sign-in. The roster guard in `handle_new_user` is
   the real gate — every unprovisioned or non-`@carrybee.com` signup is
   rejected there, and a password self-signup is rejected outright (new
   users arrive via Google or an invite only), so `disable_signup=false`
   never opens a password backdoor.
4. Confirm the **JWT secret / keys** are untouched — nothing in this
   feature changes them.

## 3. Environment variables

| Variable | Where | Required | Purpose |
| --- | --- | --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` / `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Vercel | yes | client + OAuth start |
| `SUPABASE_SERVICE_ROLE_KEY` | Vercel (server) | yes | roster API reads/writes |
| `NEXT_PUBLIC_SITE_URL` | Vercel | yes | canonical origin |
| `NEXT_PUBLIC_ENABLE_PASSWORD_LOGIN` | Vercel | no (break-glass) | `true` shows the legacy email+password form (and its Forgot-password link) on `/login`. Leave **unset in production** — Google is the default and only path. |
| `GOOGLE_SHEET_ID` | Vercel (server only) | for sheet sync | spreadsheet id from `/d/<id>/edit` |
| `GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON` | Vercel (server only) | for sheet sync | service-account key JSON as one line |

The Google Sheet must be shared with the service account's
`client_email` as **Viewer**, and its tab must be named **Sheet1**.
Neither variable reaches the browser bundle.

For **local development**: `http://localhost:3000` must be in the
Supabase redirect allow-list (above), and `.env.local` needs the two
Supabase values plus `NEXT_PUBLIC_SITE_URL=http://localhost:3000`.

## 4. Roster maintenance (Settings → Roster, super admin only)

1. Open **Settings → Roster** (hidden for non-super-admins; the API
   re-checks server-side).
2. Either **paste/upload the sheet CSV** or click **Sync from Google
   Sheet** (only when the two env vars are set).
3. **Run dry-run diff** — always first: new users, role changes, team
   changes (+added/−removed), new teams, people on the app but not on
   the sheet (listed, **never touched**), validation errors, and
   warnings when an in-app change would be overwritten.
4. **Apply changes** → confirm explicitly. The server re-validates and
   matches the input hash of the diff you saw (a sheet edited in between
   returns HTTP 409 and forces a fresh dry run). Each apply writes one
   `carrybee_audit_log` row: actor, counts, input hash — no roster
   contents, no PII.

Sheet rules the parser enforces: blank team cell = the team from the row
above; Designation first then Role text for roles (unknown = error with
the row number, never a silent default); `Key Account Management` is
stored as `KAM team`; duplicate emails merge into one person with all
their teams; exactly one super admin; every team needs ≥1 team lead;
placeholder EPIDs like `CL-1234` warn but don't fail.

## 5. Test plan

After enabling the provider and applying the roster:

| # | Case | Expected |
| --- | --- | --- |
| 1 | Sheet row with Designation **Member** → first Google sign-in | profile created, role `member`, **no** change-password redirect, team memberships from the sheet applied |
| 2 | Sheet row with Designation **Team Lead** → first sign-in | role `team_lead`, all listed teams joined with that role |
| 3 | **Head of Business** (the single super admin) → first sign-in | role `super_admin`, Settings → Roster visible, admin APIs allowed |
| 4 | `@carrybee.com` address **not** on the sheet | friendly “not on the CarryBee CRM roster…” message — never a stack trace, never an email/domain echo |
| 5 | `@gmail.com` (or any non-CarryBee) Google account | same roster message (guard rejects before anything is written) |
| 6 | Password form | hidden unless `NEXT_PUBLIC_ENABLE_PASSWORD_LOGIN=true` |

## 6. Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| “Your account is not on the CarryBee CRM roster…” after Google consent | address missing from the provision list, or `@carrybee.com` guard tripped | add the person to the sheet and **apply** the roster, then sign in again |
| Same message although the person is on the sheet | the sheet’s **Mail** cell differs from the Google primary address (aliases, dots, old address) | make the sheet cell exactly the Google primary address; accounts only match by address |
| User lands back on Google’s account picker with a non-CarryBee account | consent screen is Internal to the Workspace org, or they picked the wrong account | correct for Workspace users; for External consent the DB guard still rejects them |
| `redirect_uri_mismatch` at Google | OAuth client redirect URI wrong | must be exactly `https://omhcetzbeluvuorxyvby.supabase.co/auth/v1/callback` |
| `error=server_error&error_code=database_error` on `/auth/callback` | the DB guard rejected the signup | handled — shows the roster message; check the person is provisioned |
| New Google user blocked with “Signups not allowed for this instance” | Supabase `disable_signup` is true | set it false (Auth → Sign In / Providers → Email settings); the roster guard remains the gate |
| “Google Sheet sync is not configured” | env vars missing or sheet not shared | set `GOOGLE_SHEET_ID` + `GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON`, share the sheet with the service account as Viewer, tab named `Sheet1` |
| Changed-password legacy user sent to `/change-password` after Google sign-in | stale `force_password_change` | the identity guard clears it on the first verified Google identity link; if it persists, sign out and back in once |
