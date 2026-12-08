import { afterEach, describe, expect, it, vi } from "vitest";

// getCurrentAccount resolves the caller's account context. The
// regression this file guards (issue #294): account loading must NOT
// depend on a PostgREST embedded FK join (`accounts!inner`), because a
// stale schema cache makes that embed fail hard and blanks the whole
// context. It must instead read the profile and then the account with
// two plain point queries.

// ------------------------------------------------------------
// Chainable Supabase query-builder mock. Each `.from(table)` hands back
// a thenable builder pre-loaded with the result queued for that table,
// so we can assert which tables were queried and with what filters.
// ------------------------------------------------------------
interface BuilderCall {
  table: string;
  columns?: string;
  eqArgs: [string, unknown][];
  inArgs: [string, unknown[]][];
}

function makeClient(opts: {
  user: { id: string } | null;
  userErr?: unknown;
  byTable: Record<string, { data: unknown; error: unknown }>;
}) {
  const calls: BuilderCall[] = [];

  const from = (table: string) => {
    const call: BuilderCall = { table, eqArgs: [], inArgs: [] };
    calls.push(call);
    const builder = {
      select(columns: string) {
        call.columns = columns;
        return builder;
      },
      eq(col: string, val: unknown) {
        call.eqArgs.push([col, val]);
        return builder;
      },
      in(col: string, vals: unknown[]) {
        call.inArgs.push([col, vals]);
        return builder;
      },
      maybeSingle() {
        return Promise.resolve(
          opts.byTable[table] ?? { data: null, error: null },
        );
      },
      // Awaiting the builder directly resolves the canned table result
      // (used by queries without maybeSingle, e.g. the team-lead scope
      // lookup in requireCarryBeeTeamMembersView).
      then(
        onFulfilled?: (value: unknown) => unknown,
        onRejected?: (reason: unknown) => unknown,
      ) {
        return Promise.resolve(
          opts.byTable[table] ?? { data: null, error: null },
        ).then(onFulfilled, onRejected);
      },
    };
    return builder;
  };

  return {
    calls,
    client: {
      auth: {
        getUser: () =>
          Promise.resolve({
            data: { user: opts.user },
            error: opts.userErr ?? null,
          }),
      },
      from,
    },
  };
}

const createClient = vi.fn();
vi.mock("@/lib/supabase/server", () => ({
  createClient: () => createClient(),
}));

const {
  getCurrentAccount,
  requireCarryBeeSuperAdmin,
  requireCarryBeeTeamMembersView,
  UnauthorizedError,
  ForbiddenError,
} = await import('./account');

afterEach(() => {
  vi.clearAllMocks();
});

describe("getCurrentAccount", () => {
  it("resolves context via a plain accounts lookup, not an embedded join", async () => {
    const { client, calls } = makeClient({
      user: { id: "user-1" },
      byTable: {
        profiles: {
          data: { account_id: "acct-1", account_role: "owner" },
          error: null,
        },
        accounts: { data: { id: "acct-1", name: "Acme" }, error: null },
      },
    });
    createClient.mockReturnValue(client);

    const ctx = await getCurrentAccount();

    expect(ctx).toMatchObject({
      userId: "user-1",
      accountId: "acct-1",
      role: "owner",
      account: { id: "acct-1", name: "Acme" },
    });

    // Two queries: profiles by user_id, then accounts by id. Neither
    // selects an embedded relationship — the regression guard.
    expect(calls.map((c) => c.table)).toEqual(["profiles", "accounts"]);
    expect(calls[0].columns).not.toMatch(/accounts!/);
    expect(calls[0].eqArgs).toEqual([["user_id", "user-1"]]);
    expect(calls[1].columns).not.toMatch(/accounts!/);
    expect(calls[1].eqArgs).toEqual([["id", "acct-1"]]);
  });

  it("throws UnauthorizedError when there is no session", async () => {
    const { client } = makeClient({ user: null, byTable: {} });
    createClient.mockReturnValue(client);
    await expect(getCurrentAccount()).rejects.toBeInstanceOf(UnauthorizedError);
  });

  it("maps a profiles query error to 'Could not load account context'", async () => {
    const { client } = makeClient({
      user: { id: "user-1" },
      byTable: {
        profiles: { data: null, error: { code: "PGRST200" } },
      },
    });
    createClient.mockReturnValue(client);
    await expect(getCurrentAccount()).rejects.toThrow(
      "Could not load account context",
    );
  });

  it("maps an accounts query error to 'Could not load account context'", async () => {
    // The exact #294 shape if the embed were still in play, but now on
    // the decoupled accounts lookup: profile resolves, account read errors.
    const { client } = makeClient({
      user: { id: "user-1" },
      byTable: {
        profiles: {
          data: { account_id: "acct-1", account_role: "admin" },
          error: null,
        },
        accounts: { data: null, error: { code: "PGRST200" } },
      },
    });
    createClient.mockReturnValue(client);
    const err = await getCurrentAccount().catch((e) => e);
    expect(err).toBeInstanceOf(ForbiddenError);
    expect(err.message).toBe("Could not load account context");
  });

  it("rejects a profile not linked to an account", async () => {
    const { client } = makeClient({
      user: { id: "user-1" },
      byTable: {
        profiles: { data: { account_id: null, account_role: null }, error: null },
      },
    });
    createClient.mockReturnValue(client);
    await expect(getCurrentAccount()).rejects.toThrow(
      "Profile is not linked to an account",
    );
  });

  it("rejects an account_id that resolves to no readable account", async () => {
    const { client } = makeClient({
      user: { id: "user-1" },
      byTable: {
        profiles: {
          data: { account_id: "acct-1", account_role: "viewer" },
          error: null,
        },
        accounts: { data: null, error: null },
      },
    });
    createClient.mockReturnValue(client);
    await expect(getCurrentAccount()).rejects.toThrow(
      "Profile is not linked to an account",
    );
  });

  it('authorizes inherited account-management routes by CarryBee role only', async () => {
    const { client } = makeClient({
      user: { id: 'root-user' },
      byTable: {
        profiles: {
          data: {
            account_id: 'acct-1',
            account_role: 'owner',
            carrybee_role: 'super_admin',
          },
          error: null,
        },
        accounts: { data: { id: 'acct-1', name: 'CarryBee' }, error: null },
      },
    });
    createClient.mockReturnValue(client);
    await expect(requireCarryBeeSuperAdmin()).resolves.toMatchObject({
      userId: 'root-user',
      carrybeeRole: 'super_admin',
    });
  });

  it('does not authorize a legacy owner unless their CarryBee role is super_admin', async () => {
    const { client } = makeClient({
      user: { id: 'legacy-owner' },
      byTable: {
        profiles: {
          data: {
            account_id: 'acct-1',
            account_role: 'owner',
            carrybee_role: 'member',
          },
          error: null,
        },
        accounts: { data: { id: 'acct-1', name: 'Legacy' }, error: null },
      },
    });
    createClient.mockReturnValue(client);
    await expect(requireCarryBeeSuperAdmin()).rejects.toBeInstanceOf(
      ForbiddenError,
    );
  });
});

describe('requireCarryBeeTeamMembersView', () => {
  function contextFor(
    userId: string,
    carrybeeRole: string,
    byTable: Record<string, { data: unknown; error: unknown }>,
  ) {
    const { client, calls } = makeClient({
      user: { id: userId },
      byTable: {
        profiles: {
          data: {
            account_id: 'acct-1',
            account_role: 'admin',
            carrybee_role: carrybeeRole,
          },
          error: null,
        },
        accounts: { data: { id: 'acct-1', name: 'CarryBee' }, error: null },
        ...byTable,
      },
    });
    createClient.mockReturnValue(client);
    return { calls };
  }

  it('gives a super admin the account-wide view without touching team_members', async () => {
    const { calls } = contextFor('root-user', 'super_admin', {});
    const { leadTeamIds } = await requireCarryBeeTeamMembersView();
    expect(leadTeamIds).toBeNull();
    expect(calls.map((c) => c.table)).not.toContain('team_members');
  });

  it('scopes a team lead to the team ids they lead', async () => {
    const { calls } = contextFor('lead-user', 'team_lead', {
      team_members: {
        data: [{ team_id: 'team-1' }, { team_id: 'team-2' }],
        error: null,
      },
    });
    const { leadTeamIds } = await requireCarryBeeTeamMembersView();
    expect(leadTeamIds).toEqual(['team-1', 'team-2']);
    const teamCall = calls.find((c) => c.table === 'team_members');
    expect(teamCall?.columns).toBe('team_id');
    expect(teamCall?.eqArgs).toEqual([
      ['user_id', 'lead-user'],
      ['role_in_team', 'team_lead'],
    ]);
  });

  it('returns an empty scope for a team lead with no lead rows', async () => {
    contextFor('lead-user', 'team_lead', {
      team_members: { data: [], error: null },
    });
    await expect(requireCarryBeeTeamMembersView()).resolves.toMatchObject({
      leadTeamIds: [],
    });
  });

  it('forbids members with the same message as requireCarryBeeSuperAdmin', async () => {
    contextFor('member-user', 'member', {});
    await expect(requireCarryBeeTeamMembersView()).rejects.toBeInstanceOf(
      ForbiddenError,
    );
  });
});
