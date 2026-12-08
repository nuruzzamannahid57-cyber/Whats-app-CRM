import { describe, expect, it } from 'vitest';

import type { RosterUser } from './roster';
import { buildRosterScreenDiff, type RosterScreenState } from './seed-plan';

// Synthetic fixtures only — fake names and @example-carrybee.test
// addresses, never the real roster.
const DOMAIN = 'example-carrybee.test';

function user(
  email: string,
  role: RosterUser['role'],
  teams: Array<{ name: string; role: 'team_lead' | 'member' }>,
  fullName = 'Fixture Person'
): RosterUser {
  return {
    fullName,
    email: `${email}@${DOMAIN}`,
    epid: null,
    designation: role === 'super_admin' ? 'Head of Business' : 'Team Lead',
    role,
    teams,
  };
}

function state(partial: Partial<RosterScreenState>): RosterScreenState {
  return {
    users: [],
    authUsers: [],
    profiles: [],
    provisions: [],
    teams: [],
    memberships: [],
    provisionTeams: [],
    ...partial,
  };
}

const TEAM_A = { id: 'team-a', name: 'Alpha Team', slug: 'alpha-team' };
const TEAM_B = { id: 'team-b', name: 'Beta Team', slug: 'beta-team' };

describe('buildRosterScreenDiff', () => {
  it('lists people with no auth user as new users', () => {
    const diff = buildRosterScreenDiff(
      state({
        users: [
          user('alice', 'team_lead', [{ name: 'Alpha Team', role: 'team_lead' }]),
        ],
        provisions: [{ email: `alice@${DOMAIN}` }],
        teams: [TEAM_A],
      })
    );

    expect(diff.newUsers).toEqual([
      { email: `alice@${DOMAIN}`, fullName: 'Fixture Person', role: 'team_lead' },
    ]);
    expect(diff.roleChanges).toEqual([]);
    expect(diff.teamChanges).toEqual([]);
  });

  it('reports role changes for existing users and warns on in-app overwrite', () => {
    const diff = buildRosterScreenDiff(
      state({
        users: [
          user('alice', 'team_lead', [{ name: 'Alpha Team', role: 'team_lead' }]),
        ],
        authUsers: [{ id: 'u1', email: `alice@${DOMAIN}` }],
        profiles: [
          {
            user_id: 'u1',
            email: `alice@${DOMAIN}`,
            account_id: 'a1',
            carrybee_role: 'member',
          },
        ],
        teams: [TEAM_A],
        memberships: [
          { team_id: 'team-a', user_id: 'u1', role_in_team: 'member' },
        ],
      })
    );

    expect(diff.newUsers).toEqual([]);
    expect(diff.roleChanges).toEqual([
      {
        email: `alice@${DOMAIN}`,
        current: 'member',
        next: 'team_lead',
        overwritesInApp: true,
      },
    ]);
    expect(diff.warnings.join(' ')).toContain('overwrite the in-app role');
    // Same team membership → no team change.
    expect(diff.teamChanges).toEqual([]);
  });

  it('reports added and removed teams for existing users', () => {
    const diff = buildRosterScreenDiff(
      state({
        users: [
          // Roster now only has Alpha; the in-app membership still holds
          // Alpha + Beta → Beta must be listed as removed.
          user('alice', 'team_lead', [
            { name: 'Alpha Team', role: 'team_lead' },
          ]),
        ],
        authUsers: [{ id: 'u1', email: `alice@${DOMAIN}` }],
        profiles: [
          {
            user_id: 'u1',
            email: `alice@${DOMAIN}`,
            account_id: 'a1',
            carrybee_role: 'team_lead',
          },
        ],
        teams: [TEAM_A, TEAM_B],
        memberships: [
          { team_id: 'team-a', user_id: 'u1', role_in_team: 'team_lead' },
          { team_id: 'team-b', user_id: 'u1', role_in_team: 'team_lead' },
        ],
      })
    );

    expect(diff.teamChanges).toEqual([
      {
        email: `alice@${DOMAIN}`,
        added: [],
        removed: ['Beta Team'],
        overwritesInApp: true,
      },
    ]);
    expect(diff.warnings.join(' ')).toContain('overwrite in-app team memberships');
  });

  it('treats not-yet-signed-in users as new (no separate team changes)', () => {
    const diff = buildRosterScreenDiff(
      state({
        users: [
          user('bob', 'member', [{ name: 'Beta Team', role: 'member' }]),
        ],
        authUsers: [],
        provisions: [{ email: `bob@${DOMAIN}` }],
        teams: [TEAM_A, TEAM_B],
        provisionTeams: [
          { provision_email: `bob@${DOMAIN}`, team_id: 'team-a', role_in_team: 'member' },
        ],
      })
    );

    // Bob is still "new" (no auth user) — his teams ride along with signup,
    // so no separate team change is raised.
    expect(diff.newUsers.map((entry) => entry.email)).toEqual([`bob@${DOMAIN}`]);
    expect(diff.teamChanges).toEqual([]);
  });

  it('lists people missing from the sheet without scheduling changes', () => {
    const diff = buildRosterScreenDiff(
      state({
        users: [
          user('alice', 'team_lead', [{ name: 'Alpha Team', role: 'team_lead' }]),
        ],
        authUsers: [
          { id: 'u1', email: `alice@${DOMAIN}` },
          { id: 'u2', email: `oldtimer@${DOMAIN}` },
        ],
        profiles: [
          { user_id: 'u1', email: `alice@${DOMAIN}`, account_id: 'a1' },
          { user_id: 'u2', email: `oldtimer@${DOMAIN}`, account_id: 'a1' },
        ],
        provisions: [
          { email: `alice@${DOMAIN}` },
          { email: `ghost@${DOMAIN}` },
        ],
        teams: [TEAM_A],
        memberships: [
          { team_id: 'team-a', user_id: 'u1', role_in_team: 'team_lead' },
        ],
      })
    );

    expect(diff.missingFromSheet).toEqual([
      `ghost@${DOMAIN}`,
      `oldtimer@${DOMAIN}`,
    ]);
    // Listed only: nothing in the diff schedules them for deactivation.
    expect(JSON.stringify(diff)).not.toContain('deactivate');
  });

  it('detects teams the sheet introduces', () => {
    const diff = buildRosterScreenDiff(
      state({
        users: [
          user('alice', 'team_lead', [
            { name: 'Alpha Team', role: 'team_lead' },
            { name: 'Brand New Team', role: 'member' },
          ]),
        ],
        teams: [TEAM_A],
      })
    );

    expect(diff.newTeams).toEqual(['Brand New Team']);
  });

  it('flags a not-yet-created user only once even with provision rows', () => {
    const diff = buildRosterScreenDiff(
      state({
        users: [
          user('alice', 'team_lead', [{ name: 'Alpha Team', role: 'team_lead' }]),
        ],
        provisions: [{ email: `alice@${DOMAIN}`, carrybee_role: 'member' }],
        teams: [TEAM_A],
      })
    );

    expect(diff.newUsers).toHaveLength(1);
    expect(diff.roleChanges).toEqual([]);
  });
});
