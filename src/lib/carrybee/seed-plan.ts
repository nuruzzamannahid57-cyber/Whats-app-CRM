import type { RosterUser } from './roster';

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
