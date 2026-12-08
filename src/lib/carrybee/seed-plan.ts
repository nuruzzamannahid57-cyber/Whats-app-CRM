import type { CarryBeeRole, RosterUser } from './roster';

export interface ExistingAuthUser {
  id: string;
  email?: string;
}

export interface ExistingProfile {
  user_id: string;
  email: string | null;
  account_id: string | null;
  is_active?: boolean;
  force_password_change?: boolean;
}

export interface ExistingProvision {
  email: string;
}

/** Profile row as the roster screen reads it (role fields included). */
export interface ExistingProfileRecord extends ExistingProfile {
  full_name?: string | null;
  carrybee_role?: CarryBeeRole | null;
  epid?: string | null;
  designation?: string | null;
}

/** Provision row as the roster screen reads it. */
export interface ExistingProvisionRecord extends ExistingProvision {
  full_name?: string | null;
  designation?: string | null;
  carrybee_role?: CarryBeeRole | null;
  epid?: string | null;
}

/** carrybee_provision_teams row (roster intentions before Google signup). */
export interface ExistingProvisionTeam {
  provision_email: string;
  team_id: string;
  role_in_team: string;
}

export interface ExistingTeam {
  id: string;
  name: string;
  slug: string;
}

export interface ExistingMembership {
  team_id: string;
  user_id: string;
  role_in_team: string;
}

export function normalizeEmail(email: string | null | undefined): string {
  return email?.trim().toLowerCase() ?? '';
}

export function slugifyTeam(value: string): string {
  return value
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

export function buildRosterSyncPlan(input: {
  users: RosterUser[];
  authUsers: ExistingAuthUser[];
  profiles: ExistingProfile[];
  provisions: ExistingProvision[];
  teams: ExistingTeam[];
  memberships: ExistingMembership[];
}) {
  const rosterEmails = new Set(input.users.map((user) => user.email));
  const authByEmail = new Map(
    input.authUsers
      .map((user) => [normalizeEmail(user.email), user] as const)
      .filter(([email]) => email)
  );
  const profilesByEmail = new Map(
    input.profiles
      .map((profile) => [normalizeEmail(profile.email), profile] as const)
      .filter(([email]) => email)
  );
  const provisionEmails = new Set(
    input.provisions.map((provision) => normalizeEmail(provision.email))
  );
  const existingTeamByName = new Map(input.teams.map((team) => [team.name, team]));
  const rosterTeamNames = [
    ...new Set(input.users.flatMap((user) => user.teams.map((team) => team.name))),
  ];
  const expectedTeamRows = rosterTeamNames.map((name) => ({
    name,
    slug: slugifyTeam(name),
  }));
  if (new Set(expectedTeamRows.map((team) => team.slug)).size !== expectedTeamRows.length) {
    throw new Error('Distinct roster team names produce a duplicate team slug.');
  }

  const expectedMembershipKeys = new Set<string>();
  for (const user of input.users) {
    const auth = authByEmail.get(user.email);
    if (!auth) continue;
    for (const { name } of user.teams) {
      const team = existingTeamByName.get(name);
      if (team) expectedMembershipKeys.add(`${team.id}:${auth.id}`);
    }
  }

  const deactivateMissingEmails = new Set<string>();
  for (const profile of input.profiles) {
    const email = normalizeEmail(profile.email);
    if (email && !rosterEmails.has(email)) deactivateMissingEmails.add(email);
  }
  for (const email of provisionEmails) {
    if (email && !rosterEmails.has(email)) deactivateMissingEmails.add(email);
  }

  const inactiveRosterUsers = input.users
    .filter((user) => profilesByEmail.get(user.email)?.is_active === false)
    .map((user) => user.email)
    .sort();

  const lockdownEmails = input.profiles
    .filter((profile) => {
      const email = normalizeEmail(profile.email);
      return email && !rosterEmails.has(email) && !provisionEmails.has(email);
    })
    .map((profile) => normalizeEmail(profile.email));

  return {
    invited: input.users
      .filter((user) => !authByEmail.has(user.email))
      .map((user) => user.email),
    updated: input.users
      .filter((user) => authByEmail.has(user.email))
      .map((user) => user.email),
    newTeams: expectedTeamRows
      .filter((team) => !input.teams.some((existing) => existing.slug === team.slug))
      .map((team) => team.name),
    deactivateMissing: [...deactivateMissingEmails].sort(),
    inactiveRosterUsers,
    removeProvisionEmails: [...provisionEmails]
      .filter((email) => email && !rosterEmails.has(email))
      .sort(),
    lockdownUnprovisioned: [...new Set(lockdownEmails)].sort(),
    pruneMemberships: input.memberships.filter(
      (membership) =>
        !expectedMembershipKeys.has(`${membership.team_id}:${membership.user_id}`)
    ),
    users: input.users,
    teamRows: expectedTeamRows,
    authByEmail,
    profilesByEmail,
    provisionEmails,
  };
}

/** Full state the roster screen needs for a dry-run diff. */
export interface RosterScreenState {
  users: RosterUser[];
  authUsers: ExistingAuthUser[];
  profiles: ExistingProfileRecord[];
  provisions: ExistingProvisionRecord[];
  teams: ExistingTeam[];
  memberships: ExistingMembership[];
  provisionTeams: ExistingProvisionTeam[];
}

/**
 * Dry-run diff between the parsed sheet and the current database state.
 * Missing-from-sheet people are listed but never scheduled for changes
 * (the screen does not deactivate or prune anyone). In-app changes the
 * apply would overwrite are surfaced both per entry and as warnings.
 */
export interface RosterScreenDiff {
  newUsers: Array<{ email: string; fullName: string; role: CarryBeeRole }>;
  roleChanges: Array<{
    email: string;
    current: CarryBeeRole;
    next: CarryBeeRole;
    overwritesInApp: boolean;
  }>;
  teamChanges: Array<{
    email: string;
    added: string[];
    removed: string[];
    overwritesInApp: boolean;
  }>;
  missingFromSheet: string[];
  newTeams: string[];
  warnings: string[];
}

export function buildRosterScreenDiff(input: RosterScreenState): RosterScreenDiff {
  const authByEmail = new Map(
    input.authUsers
      .map((user) => [normalizeEmail(user.email), user] as const)
      .filter(([email]) => email)
  );
  const profilesByEmail = new Map(
    input.profiles
      .map((profile) => [normalizeEmail(profile.email), profile] as const)
      .filter(([email]) => email)
  );
  const provisionsByEmail = new Map(
    input.provisions
      .map((provision) => [normalizeEmail(provision.email), provision] as const)
      .filter(([email]) => email)
  );
  const teamNameById = new Map(input.teams.map((team) => [team.id, team.name]));
  const membershipNamesByUser = new Map<string, Set<string>>();
  for (const membership of input.memberships) {
    const name = teamNameById.get(membership.team_id);
    if (!name) continue;
    const set = membershipNamesByUser.get(membership.user_id) ?? new Set<string>();
    set.add(name);
    membershipNamesByUser.set(membership.user_id, set);
  }
  const provisionTeamNames = new Map<string, Set<string>>();
  for (const row of input.provisionTeams) {
    const email = normalizeEmail(row.provision_email);
    const name = teamNameById.get(row.team_id);
    if (!email || !name) continue;
    const set = provisionTeamNames.get(email) ?? new Set<string>();
    set.add(name);
    provisionTeamNames.set(email, set);
  }

  const newUsers: RosterScreenDiff['newUsers'] = [];
  const roleChanges: RosterScreenDiff['roleChanges'] = [];
  const teamChanges: RosterScreenDiff['teamChanges'] = [];
  const warnings: string[] = [];
  const rosterEmails = new Set<string>();

  for (const user of input.users) {
    rosterEmails.add(user.email);
    const auth = authByEmail.get(user.email);
    const profile = profilesByEmail.get(user.email);
    const provision = provisionsByEmail.get(user.email);

    if (!auth) {
      newUsers.push({
        email: user.email,
        fullName: user.fullName,
        role: user.role,
      });
      continue;
    }

    const currentRole = (profile?.carrybee_role ?? provision?.carrybee_role ?? null) as
      | CarryBeeRole
      | null;
    if (currentRole && currentRole !== user.role) {
      roleChanges.push({
        email: user.email,
        current: currentRole,
        next: user.role,
        overwritesInApp: Boolean(profile),
      });
      if (profile) {
        warnings.push(
          `Applying will overwrite the in-app role for ${user.email} (${currentRole} -> ${user.role})`
        );
      }
    }

    const desiredTeams = new Set(user.teams.map((team) => team.name));
    const currentTeams =
      membershipNamesByUser.get(auth.id) ??
      provisionTeamNames.get(user.email) ??
      new Set<string>();
    const added = [...desiredTeams].filter((name) => !currentTeams.has(name)).sort();
    const removed = [...currentTeams].filter((name) => !desiredTeams.has(name)).sort();
    if (added.length > 0 || removed.length > 0) {
      teamChanges.push({
        email: user.email,
        added,
        removed,
        overwritesInApp: Boolean(profile),
      });
      if (profile) {
        warnings.push(
          `Applying will overwrite in-app team memberships for ${user.email}`
        );
      }
    }
  }

  const missingFromSheet = [
    ...new Set(
      [...profilesByEmail.keys(), ...provisionsByEmail.keys()].filter(
        (email) => email && !rosterEmails.has(email)
      )
    ),
  ].sort();

  const existingSlugs = new Set(input.teams.map((team) => team.slug));
  const newTeams = [
    ...new Set(
      input.users
        .flatMap((user) => user.teams.map((team) => team.name))
        .filter((name) => !existingSlugs.has(slugifyTeam(name)))
    ),
  ].sort();

  return { newUsers, roleChanges, teamChanges, missingFromSheet, newTeams, warnings };
}
