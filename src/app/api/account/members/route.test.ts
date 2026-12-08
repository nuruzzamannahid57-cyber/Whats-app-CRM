import { describe, expect, it, vi, beforeEach } from 'vitest';
import { NextResponse } from 'next/server';

const mocks = vi.hoisted(() => ({
  view: vi.fn(),
}));

vi.mock('@/lib/auth/account', () => ({
  requireCarryBeeTeamMembersView: mocks.view,
  toErrorResponse: (err: unknown) => {
    const e = err as { name?: string; message?: string };
    if (e?.name === 'ForbiddenError') {
      return NextResponse.json(
        { error: e.message ?? 'forbidden' },
        { status: 403 }
      );
    }
    return NextResponse.json({ error: 'unexpected' }, { status: 500 });
  },
}));

const { GET } = await import('./route');

interface ProfileRow {
  user_id: string;
  full_name: string;
  email: string | null;
  avatar_url: string | null;
  account_role: string;
  epid: string | null;
  created_at: string;
}

const PROFILE: ProfileRow = {
  user_id: 'user-a',
  full_name: 'Member A',
  email: 'a@example.test',
  avatar_url: null,
  account_role: 'agent',
  epid: null,
  created_at: '2030-01-01T00:00:00.000Z',
};

/** Chainable supabase builder mock: records `.in` calls, resolves canned data. */
function makeBuilder(result: { data: unknown; error: unknown }, recorded: {
  inArgs: [string, unknown[]][];
}) {
  const builder: Record<string, unknown> = {};
  const chain = () => builder;
  builder.select = chain;
  builder.eq = chain;
  builder.order = chain;
  builder.in = (col: string, vals: unknown[]) => {
    recorded.inArgs.push([col, vals]);
    return builder;
  };
  builder.then = (
    onFulfilled?: (value: unknown) => unknown,
    onRejected?: (reason: unknown) => unknown
  ) => Promise.resolve(result).then(onFulfilled, onRejected);
  return builder;
}

function makeCtx(byTable: Record<string, { data: unknown; error: unknown }>, recorded: {
  inArgs: [string, unknown[]][];
  tables: string[];
}) {
  return {
    userId: 'caller-1',
    accountId: 'acct-1',
    role: 'admin',
    carrybeeRole: 'super_admin',
    supabase: {
      from: (table: string) => {
        recorded.tables.push(table);
        return makeBuilder(
          byTable[table] ?? { data: null, error: null },
          recorded
        );
      },
    },
  };
}

function recorded() {
  return { inArgs: [] as [string, unknown[]][], tables: [] as string[] };
}

beforeEach(() => {
  mocks.view.mockReset();
});

describe('GET /api/account/members — CarryBee scoping', () => {
  it('returns the whole account roster for a super admin without a user-id scope', async () => {
    const rec = recorded();
    mocks.view.mockResolvedValue({
      ctx: makeCtx({ profiles: { data: [PROFILE], error: null } }, rec),
      leadTeamIds: null,
    });

    const response = await GET();
    const payload = await response.json();

    expect(response.status).toBe(200);
    expect(payload.members).toHaveLength(1);
    expect(payload.members[0].user_id).toBe('user-a');
    // Account-wide: no `.in('user_id', …)` narrowing on profiles.
    expect(rec.inArgs).toEqual([]);
    expect(rec.tables).toEqual(['profiles']);
  });

  it('scopes a team lead to the users under the teams they lead', async () => {
    const rec = recorded();
    mocks.view.mockResolvedValue({
      ctx: makeCtx(
        {
          team_members: {
            data: [{ user_id: 'user-a' }, { user_id: 'user-b' }, { user_id: 'user-a' }],
            error: null,
          },
          profiles: { data: [PROFILE], error: null },
        },
        rec
      ),
      leadTeamIds: ['team-1'],
    });

    const response = await GET();
    const payload = await response.json();

    expect(response.status).toBe(200);
    expect(payload.members).toHaveLength(1);
    // Team scope resolved first, deduped, then applied to profiles.
    expect(rec.tables).toEqual(['team_members', 'profiles']);
    expect(rec.inArgs).toEqual([
      ['team_id', ['team-1']],
      ['user_id', ['user-a', 'user-b']],
    ]);
  });

  it('returns an empty roster for a team lead with no lead teams', async () => {
    const rec = recorded();
    mocks.view.mockResolvedValue({
      ctx: makeCtx({}, rec),
      leadTeamIds: [],
    });

    const response = await GET();
    const payload = await response.json();

    expect(response.status).toBe(200);
    expect(payload.members).toEqual([]);
    // No profiles query at all — nothing can leak past the empty scope.
    expect(rec.tables).toEqual([]);
  });

  it('403s when the guard forbids the caller (member/viewer)', async () => {
    const forbidden = new Error('This legacy account-management feature is disabled.');
    forbidden.name = 'ForbiddenError';
    mocks.view.mockRejectedValue(forbidden);

    const response = await GET();
    const payload = await response.json();

    expect(response.status).toBe(403);
    expect(payload.error).toContain('legacy account-management');
  });
});
