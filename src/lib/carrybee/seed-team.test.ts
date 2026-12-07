import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { runSeeder } from '../../../scripts/seed-team.ts';

type Row = Record<string, unknown>;

interface FakeState {
  authUsers: Row[];
  profiles: Row[];
  provisions: Row[];
  teams: Row[];
  memberships: Row[];
  invites: string[];
  membershipSyncs: Array<{ memberships: Row[]; prune: boolean }>;
  writes: string[];
}

const csv = [
  'team,full_name,email,epid,designation,role',
  'Blue,Team Lead,lead@carrybee.com,CB-1,Lead,team_lead',
  'Ops,Team Lead,lead@carrybee.com,CB-1,Lead,team_lead',
  'Blue,Super Admin,root@carrybee.com,,Admin,super_admin',
].join('\n');

let rosterDir: string;
let rosterPath: string;

afterEach(() => {
  if (rosterDir) rmSync(rosterDir, { recursive: true, force: true });
  vi.restoreAllMocks();
});

function makeClient(initial: Partial<FakeState> = {}) {
  const state: FakeState = {
    authUsers: [],
    profiles: [],
    provisions: [],
    teams: [],
    memberships: [],
    invites: [],
    membershipSyncs: [],
    writes: [],
    ...initial,
  };
  let nextUser = 1;

  const client = {
    auth: {
      admin: {
        listUsers: async () => ({ data: { users: state.authUsers }, error: null }),
        inviteUserByEmail: async (email: string) => {
          state.invites.push(email);
          const id = `invited-${nextUser++}`;
          state.authUsers.push({ id, email });
          state.profiles.push({
            user_id: id,
            email,
            account_id: `account-${id}`,
            is_active: true,
            force_password_change: true,
          });
          return { data: { user: { id, email } }, error: null };
        },
      },
    },
    from(table: string) {
      let operation: 'select' | 'update' | 'delete' = 'select';
      let payload: Row = {};
      const equals: Record<string, unknown> = {};
      const inFilters: Record<string, unknown[]> = {};
      const rows = () => {
        if (table === 'profiles') return state.profiles;
        if (table === 'carrybee_user_provisions') return state.provisions;
        if (table === 'teams') return state.teams;
        if (table === 'team_members') return state.memberships;
        return [];
      };
      const matches = (row: Row) =>
        Object.entries(equals).every(([key, value]) => row[key] === value) &&
        Object.entries(inFilters).every(([key, values]) => values.includes(row[key]));
      const result = (single = false) => {
        if (operation === 'update') {
          state.writes.push(`${table}.update`);
          for (const row of rows()) if (matches(row)) Object.assign(row, payload);
          return { data: null, error: null };
        }
        if (operation === 'delete') {
          state.writes.push(`${table}.delete`);
          const keep = rows().filter((row) => !matches(row));
          if (table === 'carrybee_user_provisions') state.provisions = keep;
          if (table === 'team_members') state.memberships = keep;
          return { data: null, error: null };
        }
        const data = rows().filter(matches);
        return { data: single ? (data[0] ?? null) : data, error: null };
      };
      const builder = {
        select() {
          operation = 'select';
          return builder;
        },
        eq(column: string, value: unknown) {
          equals[column] = value;
          return builder;
        },
        in(column: string, values: unknown[]) {
          inFilters[column] = values;
          return builder;
        },
        maybeSingle() {
          return Promise.resolve(result(true));
        },
        upsert(values: Row | Row[]) {
          state.writes.push(`${table}.upsert`);
          const items = Array.isArray(values) ? values : [values];
          for (const item of items) {
            if (table === 'teams') {
              const old = state.teams.find((row) => row.slug === item.slug);
              if (old) Object.assign(old, item);
              else state.teams.push({ ...item, id: `team-${String(item.slug)}` });
            } else if (table === 'carrybee_user_provisions') {
              const old = state.provisions.find((row) => row.email === item.email);
              if (old) Object.assign(old, item);
              else state.provisions.push({ ...item });
            }
          }
          return Promise.resolve({ data: null, error: null });
        },
        update(values: Row) {
          operation = 'update';
          payload = values;
          return builder;
        },
        delete() {
          operation = 'delete';
          return builder;
        },
        then(resolve: (value: unknown) => unknown) {
          return Promise.resolve(result()).then(resolve);
        },
      };
      return builder;
    },
    async rpc(name: string, args: { p_memberships: Row[]; p_prune: boolean }) {
      expect(name).toBe('carrybee_sync_memberships');
      state.membershipSyncs.push({
        memberships: args.p_memberships,
        prune: args.p_prune,
      });
      state.writes.push('team_members.rpc');
      const desired = new Set(
        args.p_memberships.map((row) => `${row.team_id}:${row.user_id}`)
      );
      if (args.p_prune) {
        state.memberships = state.memberships.filter((row) =>
          desired.has(`${row.team_id}:${row.user_id}`)
        );
      }
      for (const membership of args.p_memberships) {
        const old = state.memberships.find(
          (row) =>
            row.team_id === membership.team_id &&
            row.user_id === membership.user_id
        );
        if (old) Object.assign(old, membership);
        else state.memberships.push({ ...membership });
      }
      return { data: args.p_memberships.length, error: null };
    },
  };

  return { state, client };
}

function prepareRoster() {
  rosterDir = mkdtempSync(join(tmpdir(), 'carrybee-seed-test-'));
  rosterPath = join(rosterDir, 'roster.csv');
  writeFileSync(rosterPath, csv);
}

function run(
  client: ReturnType<typeof makeClient>['client'],
  state: FakeState,
  args: string[] = []
) {
  const messages: string[] = [];
  return runSeeder({
    args: [rosterPath, ...args],
    env: {
      NODE_ENV: 'test',
      NEXT_PUBLIC_SUPABASE_URL: 'https://test.supabase.co',
      SUPABASE_SERVICE_ROLE_KEY: 'test-service-role-key',
    },
    loadEnvironment: false,
    clientFactory: (() => client) as never,
    logger: { info: (message: string) => messages.push(message) },
  }).then(() => ({ messages, state }));
}

describe('roster seeder mocked client behavior', () => {
  it('validates an optional expected roster count before constructing a client', async () => {
    prepareRoster();
    const clientFactory = vi.fn();
    await expect(
      runSeeder({
        args: [rosterPath, '--expect-users=3'],
        env: {
          NODE_ENV: 'test',
          NEXT_PUBLIC_SUPABASE_URL: 'https://test.supabase.co',
          SUPABASE_SERVICE_ROLE_KEY: 'test-service-role-key',
        },
        loadEnvironment: false,
        clientFactory: clientFactory as never,
        logger: { info: () => undefined },
      })
    ).rejects.toThrow('Expected 3 unique employees after email deduplication; parsed 2.');
    expect(clientFactory).not.toHaveBeenCalled();
  });

  it('is idempotent across two runs and preserves an existing password gate', async () => {
    prepareRoster();
    const { state, client } = makeClient();

    const first = await run(client, state, ['--expect-users=2']);
    expect(state.invites).toHaveLength(2);
    expect(state.profiles.every((profile) => profile.force_password_change)).toBe(true);
    expect(first.messages.join('\n')).toContain('2 invitations sent');

    // Simulate both employees completing first login; a routine second sync
    // must neither re-invite them nor turn the password gate back on.
    for (const profile of state.profiles) profile.force_password_change = false;
    const second = await run(client, state, ['--expect-users=2']);
    expect(state.invites).toHaveLength(2);
    expect(state.profiles.every((profile) => !profile.force_password_change)).toBe(true);
    expect(second.messages.join('\n')).toContain('0 invitations sent');
    expect(state.membershipSyncs).toHaveLength(2);
    expect(state.membershipSyncs.every((sync) => !sync.prune)).toBe(true);
  });

  it('reactivates only the named inactive roster profile without changing its password gate', async () => {
    prepareRoster();
    const { state, client } = makeClient({
      authUsers: [
        { id: 'existing-lead', email: 'lead@carrybee.com' },
        { id: 'existing-root', email: 'root@carrybee.com' },
      ],
      profiles: [
        {
          user_id: 'existing-lead', email: 'lead@carrybee.com',
          account_id: 'lead-account', is_active: false,
          force_password_change: true,
        },
        {
          user_id: 'existing-root', email: 'root@carrybee.com',
          account_id: 'root-account', is_active: true,
          force_password_change: false,
        },
      ],
    });

    const result = await run(client, state, ['--reactivate=lead@carrybee.com']);
    expect(result.messages.join('\n')).toContain('lead@carrybee.com');
    expect(state.profiles[0].is_active).toBe(true);
    expect(state.profiles[0].force_password_change).toBe(true);
    expect(state.profiles[1].is_active).toBe(true);
  });

  it('shows a destructive plan without writing until --yes confirms it', async () => {
    prepareRoster();
    const staleId = 'legacy-user';
    const { state, client } = makeClient({
      authUsers: [{ id: staleId, email: 'legacy@carrybee.com' }],
      profiles: [
        {
          user_id: staleId,
          email: 'legacy@carrybee.com',
          account_id: 'legacy-account',
          is_active: true,
          force_password_change: false,
        },
      ],
      provisions: [{ email: 'legacy@carrybee.com' }],
    });

    const planned = await run(client, state, ['--deactivate-missing']);
    expect(planned.messages.join('\n')).toContain('legacy@carrybee.com');
    expect(state.writes).toHaveLength(0);
    expect(state.profiles[0].is_active).toBe(true);

    await run(client, state, ['--deactivate-missing', '--yes']);
    expect(state.profiles[0].is_active).toBe(false);
  });

  it('does not prune membership unless explicitly confirmed with --yes', async () => {
    prepareRoster();
    const { state, client } = makeClient({
      authUsers: [
        { id: 'existing-lead', email: 'lead@carrybee.com' },
        { id: 'existing-root', email: 'root@carrybee.com' },
      ],
      profiles: [
        {
          user_id: 'existing-lead', email: 'lead@carrybee.com',
          account_id: 'lead-account', is_active: true,
          force_password_change: false,
        },
        {
          user_id: 'existing-root', email: 'root@carrybee.com',
          account_id: 'root-account', is_active: true,
          force_password_change: false,
        },
      ],
      teams: [
        { id: 'old-team', name: 'Old team', slug: 'old-team' },
      ],
      memberships: [
        { team_id: 'old-team', user_id: 'existing-lead', role_in_team: 'member' },
      ],
    });

    const plan = await run(client, state, ['--prune']);
    expect(plan.messages.join('\n')).toContain('old-team');
    expect(state.membershipSyncs).toHaveLength(0);
    expect(state.memberships).toHaveLength(1);

    await run(client, state, ['--prune', '--yes']);
    expect(state.membershipSyncs.at(-1)?.prune).toBe(true);
    expect(state.memberships.some((membership) => membership.team_id === 'old-team')).toBe(false);
  });
});
