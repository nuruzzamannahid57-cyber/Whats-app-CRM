import { describe, it } from 'vitest';

// TODO placeholders only: Phase 2 team-scoped policies do not exist yet.
// Replace these with transactional Postgres assertions in supabase/ci/behavior.sql
// before enabling production merchant/customer data. See docs/phase2-rls-plan.md.
describe('Phase 2 team-scoped RLS (not implemented)', () => {
  it.todo('denies cross-team reads and writes across CRM tables and child rows');
  it.todo('allows a multi-team user only the union of assigned teams');
  it.todo('denies all authenticated data access to deactivated users');
});
