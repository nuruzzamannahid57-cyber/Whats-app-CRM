import { describe, expect, it } from 'vitest';
import { buildRosterSyncPlan } from './seed-plan';
import type { RosterUser } from './roster';

const users: RosterUser[] = [
  {
    fullName: 'Team Lead',
    email: 'lead@carrybee.com',
    epid: 'CB-1',
    designation: 'Lead',
    role: 'team_lead',
    teams: [{ name: 'New Team', role: 'team_lead' }],
  },
  {
    fullName: 'Super Admin',
    email: 'admin@carrybee.com',
    epid: 'CB-2',
    designation: 'Admin',
    role: 'super_admin',
    teams: [],
  },
];

describe('roster seeder plan', () => {
  it('plans invitations, updates, teams, pruning, deactivation and lockdown without writing', () => {
    const plan = buildRosterSyncPlan({
      users,
      authUsers: [
        { id: 'lead-id', email: 'lead@carrybee.com' },
        { id: 'legacy-id', email: 'legacy@carrybee.com' },
      ],
      profiles: [
        {
          user_id: 'lead-id',
          email: 'lead@carrybee.com',
          account_id: 'lead-account',
        },
        {
          user_id: 'legacy-id',
          email: 'legacy@carrybee.com',
          account_id: 'legacy-account',
        },
      ],
      provisions: [
        { email: 'lead@carrybee.com' },
        { email: 'legacy@carrybee.com' },
      ],
      teams: [{ id: 'team-id', name: 'New Team', slug: 'new-team' }],
      memberships: [
        { team_id: 'team-id', user_id: 'lead-id', role_in_team: 'member' },
        { team_id: 'other-team', user_id: 'legacy-id', role_in_team: 'member' },
      ],
    });

    expect(plan.invited).toEqual(['admin@carrybee.com']);
    expect(plan.updated).toEqual(['lead@carrybee.com']);
    expect(plan.deactivateMissing).toEqual(['legacy@carrybee.com']);
    expect(plan.removeProvisionEmails).toEqual(['legacy@carrybee.com']);
    expect(plan.lockdownUnprovisioned).toEqual([]);
    expect(plan.pruneMemberships).toHaveLength(1);
  });

  it('identifies inactive roster users without automatically reactivating them', () => {
    const plan = buildRosterSyncPlan({
      users,
      authUsers: [{ id: 'lead-id', email: 'lead@carrybee.com' }],
      profiles: [
        {
          user_id: 'lead-id',
          email: 'lead@carrybee.com',
          account_id: 'lead-account',
          is_active: false,
          force_password_change: true,
        },
      ],
      provisions: [{ email: 'lead@carrybee.com' }],
      teams: [],
      memberships: [],
    });
    expect(plan.inactiveRosterUsers).toEqual(['lead@carrybee.com']);
  });

  it('lists a legacy profile without a provision row for optional lockdown', () => {
    const plan = buildRosterSyncPlan({
      users,
      authUsers: [],
      profiles: [
        {
          user_id: 'old-id',
          email: 'old@carrybee.com',
          account_id: 'old-account',
        },
      ],
      provisions: [],
      teams: [],
      memberships: [],
    });
    expect(plan.lockdownUnprovisioned).toEqual(['old@carrybee.com']);
    expect(plan.deactivateMissing).toEqual(['old@carrybee.com']);
  });
});
