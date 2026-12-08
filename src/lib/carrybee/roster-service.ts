// ============================================================
// Roster screen service — the ONE code path shared by the admin
// "Roster" tab (dry-run diff + explicit confirm apply) and the
// CLI seeder's building blocks (normalizeEmail/slugifyTeam/
// buildRosterSyncPlan live in seed-plan.ts and are reused here).
//
// Rules:
//   * analyze is always a dry run; apply refuses on validation
//     errors and requires the caller to echo the input hash of
//     the diff they confirmed (so a changed sheet cannot sneak
//     through a stale confirmation).
//   * missing-from-sheet people are listed, never touched.
//   * each apply writes a carrybee_audit_log row: actor, action,
//     input hash and counts — no roster contents, no PII.
//   * no invites, no deactivations, no emails.
// ============================================================

import type { SupabaseClient } from '@supabase/supabase-js';
import { createHash } from 'node:crypto';

import { fetchSheetRosterCsv, sheetSyncConfigured, type SheetEnv } from './google-sheet';
import {
  parseSheetRoster,
  type RosterUser,
} from './roster';
import { getProfileGatePatch } from './seed-policy';
import {
  buildRosterScreenDiff,
  buildRosterSyncPlan,
  normalizeEmail,
  type RosterScreenDiff,
  type RosterScreenState,
} from './seed-plan';

export interface RosterSource {
  csv: string;
  origin: 'upload' | 'sheet';
}

export class RosterValidationError extends Error {
  readonly errors: string[];
  constructor(errors: string[]) {
    super(errors.join(' | '));
    this.name = 'RosterValidationError';
    this.errors = errors;
  }
}

export class RosterInputChangedError extends Error {
  constructor() {
    super('The roster changed since the diff was generated; run the dry run again.');
    this.name = 'RosterInputChangedError';
  }
}

/** Stable hash of the roster input the admin confirmed. */
export function rosterInputHash(csv: string): string {
  return createHash('sha256').update(csv, 'utf8').digest('hex');
}

/**
 * Resolve the roster input: either an uploaded/pasted CSV (`csv`) or a
 * live fetch from the Google Sheet (`sync`). Exactly one is required.
 */
export async function resolveRosterSource(
  input: { csv?: unknown; sync?: unknown },
  env: SheetEnv = process.env
): Promise<RosterSource> {
  const hasCsv = typeof input.csv === 'string' && input.csv.trim().length > 0;
  const wantsSync = input.sync === true;
  if (hasCsv === wantsSync) {
    throw new Error('Provide exactly one of: csv (upload/paste) or sync (Google Sheet).');
  }
  if (hasCsv) {
    return { csv: input.csv as string, origin: 'upload' };
  }
  if (!sheetSyncConfigured(env)) {
    throw new Error(
      'Google Sheet sync is not configured (GOOGLE_SHEETS_SERVICE_ACCOUNT_JSON and GOOGLE_SHEET_ID are required).'
    );
  }
  return { csv: await fetchSheetRosterCsv(env), origin: 'sheet' };
}

async function loadRosterState(admin: SupabaseClient): Promise<RosterScreenState> {
  const authUsers: Array<{ id: string; email?: string }> = [];
  const perPage = 1000;
  for (let page = 1; page <= 100; page += 1) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage });
    if (error) throw error;
    authUsers.push(
      ...data.users.map((user) => ({ id: user.id, email: user.email ?? undefined }))
    );
    if (data.users.length < perPage) break;
  }

  const [profiles, provisions, teams, memberships, provisionTeams] = await Promise.all([
    admin
      .from('profiles')
      .select('user_id, email, account_id, is_active, force_password_change, full_name, carrybee_role, epid, designation'),
    admin
      .from('carrybee_user_provisions')
      .select('email, full_name, designation, carrybee_role, epid'),
    admin.from('teams').select('id, name, slug'),
    admin.from('team_members').select('team_id, user_id, role_in_team'),
    admin.from('carrybee_provision_teams').select('provision_email, team_id, role_in_team'),
  ]);

  for (const result of [profiles, provisions, teams, memberships, provisionTeams]) {
    if (result.error) throw new Error(`Roster state load failed: ${result.error.message}`);
  }

  return {
    users: [],
    authUsers,
    profiles: (profiles.data ?? []) as RosterScreenState['profiles'],
    provisions: (provisions.data ?? []) as RosterScreenState['provisions'],
    teams: (teams.data ?? []) as RosterScreenState['teams'],
    memberships: (memberships.data ?? []) as RosterScreenState['memberships'],
    provisionTeams: (provisionTeams.data ?? []) as RosterScreenState['provisionTeams'],
  };
}

export interface RosterAnalyzeResult {
  inputHash: string;
  origin: 'upload' | 'sheet';
  users: RosterUser[];
  warnings: string[];
  errors: string[];
  diff: RosterScreenDiff | null;
}

/** Dry run: parse + full diff. Never writes anything. */
export async function analyzeRoster(
  admin: SupabaseClient,
  source: RosterSource
): Promise<RosterAnalyzeResult> {
  const parsed = parseSheetRoster(source.csv);
  const inputHash = rosterInputHash(source.csv);
  if (parsed.errors.length > 0) {
    return {
      inputHash,
      origin: source.origin,
      users: parsed.users,
      warnings: parsed.warnings,
      errors: parsed.errors,
      diff: null,
    };
  }

  const state = await loadRosterState(admin);
  state.users = parsed.users;
  const diff = buildRosterScreenDiff(state);

  return {
    inputHash,
    origin: source.origin,
    users: parsed.users,
    warnings: parsed.warnings,
    errors: [],
    diff,
  };
}

export interface RosterApplyResult {
  inputHash: string;
  origin: 'upload' | 'sheet';
  counts: {
    newUsers: number;
    roleChanges: number;
    teamChanges: number;
    newTeams: number;
    profilesUpdated: number;
    provisionsUpserted: number;
    provisionTeamsApplied: number;
    membershipsSynced: number;
    missingFromSheet: number;
  };
}

/**
 * Apply the roster after a confirmed dry run. Re-parses and re-diffs
 * server-side: validation errors abort, and `expectedInputHash` must match
 * the current input so the admin can only apply the exact diff they saw.
 */
export async function applyRoster(
  admin: SupabaseClient,
  source: RosterSource,
  expectedInputHash: string,
  actorUserId: string | null
): Promise<RosterApplyResult> {
  const parsed = parseSheetRoster(source.csv);
  if (parsed.errors.length > 0) {
    throw new RosterValidationError(parsed.errors);
  }
  const inputHash = rosterInputHash(source.csv);
  if (inputHash !== expectedInputHash) {
    throw new RosterInputChangedError();
  }

  const state = await loadRosterState(admin);
  state.users = parsed.users;
  const diff = buildRosterScreenDiff(state);
  const plan = buildRosterSyncPlan({
    users: parsed.users,
    authUsers: state.authUsers,
    profiles: state.profiles,
    provisions: state.provisions,
    teams: state.teams,
    memberships: state.memberships,
  });

  // 1. Teams (create missing, refresh names of existing).
  if (plan.teamRows.length > 0) {
    const { error } = await admin
      .from('teams')
      .upsert(plan.teamRows, { onConflict: 'slug' });
    if (error) throw new Error(`Team upsert failed: ${error.message}`);
  }

  const teamLookup = await admin.from('teams').select('id, name, slug');
  if (teamLookup.error) {
    throw new Error(`Team lookup failed: ${teamLookup.error.message}`);
  }
  const teamByName = new Map(
    ((teamLookup.data ?? []) as Array<{ id: string; name: string; slug: string }>).map(
      (team) => [team.name, team] as const
    )
  );
  const teamIdByName = new Map<string, string>();
  for (const user of parsed.users) {
    for (const team of user.teams) {
      const resolved = teamByName.get(team.name);
      if (!resolved) throw new Error(`Team "${team.name}" could not be resolved after upsert.`);
      teamIdByName.set(team.name, resolved.id);
    }
  }

  // 2. Provisions (identity + role source for future Google sign-ins).
  const provisionRows = parsed.users.map((user) => ({
    email: user.email,
    full_name: user.fullName,
    designation: user.designation,
    carrybee_role: user.role,
    epid: user.epid,
  }));
  if (provisionRows.length > 0) {
    const { error } = await admin
      .from('carrybee_user_provisions')
      .upsert(provisionRows, { onConflict: 'email' });
    if (error) throw new Error(`Provision upsert failed: ${error.message}`);
  }

  // 3. Provision team intentions (applied by handle_new_user on signup).
  const rosterEmails = parsed.users.map((user) => user.email);
  const {
    error: provisionTeamsDeleteError,
  } = await admin
    .from('carrybee_provision_teams')
    .delete()
    .in('provision_email', rosterEmails);
  if (provisionTeamsDeleteError) {
    throw new Error(`Provision team reset failed: ${provisionTeamsDeleteError.message}`);
  }
  const provisionTeamRows = parsed.users.flatMap((user) =>
    user.teams.map((team) => ({
      provision_email: user.email,
      team_id: teamIdByName.get(team.name)!,
      role_in_team: team.role,
    }))
  );
  if (provisionTeamRows.length > 0) {
    const { error } = await admin.from('carrybee_provision_teams').insert(provisionTeamRows);
    if (error) throw new Error(`Provision team insert failed: ${error.message}`);
  }

  // 4. Existing users: sync profile fields from the sheet. The gate patch
  //    stays empty (newlyInvited/resetPasswordFlag false) so an apply never
  //    touches the change-password state.
  const gatePatch = getProfileGatePatch({ newlyInvited: false, resetPasswordFlag: false });
  const authByEmail = new Map(
    state.authUsers
      .map((user) => [normalizeEmail(user.email), user] as const)
      .filter(([email]) => email)
  );
  let profilesUpdated = 0;
  for (const user of parsed.users) {
    const auth = authByEmail.get(user.email);
    if (!auth) continue;
    const { error } = await admin
      .from('profiles')
      .update({
        ...gatePatch,
        full_name: user.fullName,
        email: user.email,
        epid: user.epid,
        designation: user.designation,
        carrybee_role: user.role,
      })
      .eq('user_id', auth.id);
    if (error) throw new Error(`Profile update failed for ${user.email}: ${error.message}`);
    profilesUpdated += 1;
  }

  // 5. Memberships for existing users. The payload keeps every membership
  //    of people NOT on the sheet (listed-not-touched) and replaces roster
  //    people's memberships with the sheet's intent (prune).
  const rosterUserIds = new Set(
    parsed.users
      .map((user) => authByEmail.get(user.email)?.id)
      .filter((id): id is string => Boolean(id))
  );
  const desiredMemberships = parsed.users.flatMap((user) => {
    const authId = authByEmail.get(user.email)?.id;
    if (!authId) return [];
    return user.teams.map((team) => ({
      team_id: teamIdByName.get(team.name)!,
      user_id: authId,
      role_in_team: team.role,
    }));
  });
  const keepMemberships = [
    ...desiredMemberships,
    ...state.memberships.filter((membership) => !rosterUserIds.has(membership.user_id)),
  ];
  const { error: syncError, data: synced } = await admin.rpc('carrybee_sync_memberships', {
    p_memberships: keepMemberships,
    p_prune: true,
  });
  if (syncError) throw new Error(`Membership sync failed: ${syncError.message}`);
  const membershipsSynced =
    typeof synced === 'number' ? synced : desiredMemberships.length;

  // 6. Audit: actor, action, input hash and counts only — no roster PII.
  const counts: RosterApplyResult['counts'] = {
    newUsers: diff.newUsers.length,
    roleChanges: diff.roleChanges.length,
    teamChanges: diff.teamChanges.length,
    newTeams: diff.newTeams.length,
    profilesUpdated,
    provisionsUpserted: provisionRows.length,
    provisionTeamsApplied: provisionTeamRows.length,
    membershipsSynced,
    missingFromSheet: diff.missingFromSheet.length,
  };
  const { error: auditError } = await admin.from('carrybee_audit_log').insert({
    actor_user_id: actorUserId,
    action: 'roster.apply',
    input_hash: inputHash,
    counts,
  });
  if (auditError) throw new Error(`Audit log insert failed: ${auditError.message}`);

  return { inputHash, origin: source.origin, counts };
}
