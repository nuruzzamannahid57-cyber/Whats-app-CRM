import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

const migration = readFileSync(
  resolve(process.cwd(), 'supabase/migrations/061_carrybee_foundation.sql'),
  'utf8'
);
const legacyAccountMoveMigration = readFileSync(
  resolve(process.cwd(), 'supabase/migrations/062_guard_legacy_account_moves.sql'),
  'utf8'
);
const supportedLocaleMigration = readFileSync(
  resolve(process.cwd(), 'supabase/migrations/063_supported_profile_locales.sql'),
  'utf8'
);

describe('CarryBee foundation migration security', () => {
  it.each(['teams', 'team_members', 'carrybee_user_provisions'])(
    'enables RLS on %s',
    (table) => {
      expect(migration).toMatch(
        new RegExp(
          `ALTER TABLE public\\.${table} ENABLE ROW LEVEL SECURITY`,
          'i'
        )
      );
    }
  );

  it('keeps roster pre-provision records inaccessible to browser roles', () => {
    expect(migration).toMatch(
      /REVOKE ALL ON TABLE public\.carrybee_user_provisions FROM PUBLIC, anon, authenticated/i
    );
    expect(migration).toMatch(
      /GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public\.carrybee_user_provisions TO service_role/i
    );
    expect(migration).not.toMatch(
      /CREATE POLICY [\s\S]{0,120}ON public\.carrybee_user_provisions/i
    );
  });

  it('allows a team lead to manage members only as ordinary members, not promote leads', () => {
    expect(migration).toMatch(
      /carrybee_is_team_lead\(team_id\) AND role_in_team = 'member'/i
    );
    expect(migration).toMatch(
      /carrybee_team_members_update[\s\S]*?WITH CHECK/i
    );
  });

  it('blocks inactive and first-login users at the existing account RLS helper', () => {
    expect(migration).toMatch(/AND p\.is_active[\s\S]{0,80}AND NOT p\.force_password_change/i);
  });

  it('rejects unprovisioned/non-CarryBee Auth users and requires a password reset', () => {
    expect(migration).toMatch(/Only @carrybee\.com accounts are permitted/i);
    expect(migration).toMatch(/not been pre-provisioned by CarryBee IT/i);
    expect(migration).toMatch(/v_provision\.carrybee_role, TRUE/i);
  });

  it('clears the first-login gate only after an Auth password hash changes', () => {
    expect(migration).toMatch(
      /NEW\.encrypted_password IS DISTINCT FROM OLD\.encrypted_password[\s\S]*?SET force_password_change = FALSE[\s\S]*?CREATE TRIGGER carrybee_first_password_change/i
    );
  });

  it('does not deactivate legacy profiles while applying the migration', () => {
    expect(migration).not.toMatch(
      /UPDATE public\.profiles p\s+SET is_active = FALSE/i
    );
    expect(migration).toMatch(/--lockdown-unprovisioned/);
  });

  it('derives the legacy account role from CarryBee role', () => {
    expect(migration).toMatch(/CREATE TRIGGER zz_carrybee_profile_role_sync[\s\S]*?sync_carrybee_account_role/i);
    expect(migration).toMatch(/WHEN 'super_admin' THEN 'owner'/i);
    expect(migration).toMatch(/WHEN 'team_lead' THEN 'admin'/i);
    expect(migration).toMatch(/WHEN 'member' THEN 'agent'/i);
    expect(migration).toMatch(/UPDATE public\.profiles[\s\S]{0,350}WHERE account_role IS DISTINCT FROM CASE carrybee_role/i);
  });

  it('guards SECURITY DEFINER legacy invitation account moves for non-super-admins', () => {
    expect(legacyAccountMoveMigration).toMatch(/BEFORE UPDATE OF account_id ON public\.profiles/i);
    expect(legacyAccountMoveMigration).toMatch(/OLD\.carrybee_role <> 'super_admin'/i);
    expect(legacyAccountMoveMigration).toMatch(/insufficient_privilege/i);
  });

  it('normalizes Bengali preferences and disallows the locale without a catalogue', () => {
    expect(supportedLocaleMigration).toMatch(/SET preferred_locale = 'en'[\s\S]*?WHERE preferred_locale = 'bn'/i);
    expect(supportedLocaleMigration).toMatch(/CHECK \(preferred_locale IN \('en', 'ko', 'pt', 'es'\)\)/i);
  });
});
