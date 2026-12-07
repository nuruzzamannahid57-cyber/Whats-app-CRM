import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { readdirSync } from 'node:fs';
import { join } from 'node:path';
import { NextRequest } from 'next/server';

// --- Scenario knobs the mock reads -----------------------------------------
// `mockUser`         — what getUser() resolves to (a refreshed session ⇒ user,
//                      or null for the logged-out path).
// `refreshedCookies` — cookies Supabase writes via setAll() during getUser(),
//                      i.e. the freshly *rotated* auth token. The whole point
//                      of the test is that these must survive onto whatever
//                      response the proxy returns — including redirects.
let mockUser: { id: string; email?: string } | null = null;
let mockProfile: {
  is_active: boolean;
  force_password_change: boolean;
  carrybee_role: string;
} | null = {
  is_active: true,
  force_password_change: false,
  carrybee_role: 'member',
};
let refreshedCookies: Array<{
  name: string;
  value: string;
  options: Record<string, unknown>;
}> = [];

vi.mock('@supabase/ssr', () => ({
  createServerClient: (
    _url: string,
    _key: string,
    opts: {
      cookies: { setAll: (c: typeof refreshedCookies) => void };
    }
  ) => ({
    auth: {
      // Mirrors real auth-js: an expired access token is transparently
      // refreshed inside getUser(), which rotates the refresh token and
      // pushes the new cookies through setAll() before resolving.
      getUser: async () => {
        if (refreshedCookies.length) opts.cookies.setAll(refreshedCookies);
        return { data: { user: mockUser } };
      },
    },
    from: (table: string) => ({
      select: () => ({
        eq: () => ({
          maybeSingle: async () => ({
            data: table === 'profiles' ? mockProfile : null,
            error: null,
          }),
        }),
      }),
    }),
  }),
}));

// Imported after the mock is registered.
const { proxy } = await import('./proxy');

function findApiRoutePaths(directory: string, prefix = '/api'): string[] {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) {
      return findApiRoutePaths(path, `${prefix}/${entry.name}`);
    }
    return entry.isFile() && entry.name === 'route.ts' ? [prefix] : [];
  });
}

const apiRoutePaths = findApiRoutePaths(join(__dirname, 'app', 'api')).sort();
const browserSessionApiPaths = apiRoutePaths.filter(
  (path) => path !== '/api/whatsapp/webhook'
);
const concreteRoutePath = (path: string) =>
  path
    .split('/')
    .map((segment) => (segment.startsWith('[') ? 'test-value' : segment))
    .join('/');

beforeEach(() => {
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'https://test.supabase.co';
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'anon-key';
  mockUser = null;
  mockProfile = {
    is_active: true,
    force_password_change: false,
    carrybee_role: 'member',
  };
  refreshedCookies = [];
});

afterEach(() => vi.clearAllMocks());

const ROTATED = {
  name: 'sb-test-auth-token',
  value: 'rotated-refresh-token',
  options: { path: '/', httpOnly: true },
};

describe('proxy — refreshed auth cookies survive redirects', () => {
  it('carries the rotated token when redirecting a signed-in user off /login', async () => {
    mockUser = { id: 'user-1' };
    refreshedCookies = [ROTATED];

    const res = await proxy(new NextRequest('https://app.test/login'));

    // Redirect to /dashboard…
    expect(res.status).toBe(307);
    expect(res.headers.get('location')).toContain('/dashboard');
    // …and the rotated cookie MUST ride along, otherwise the browser keeps
    // replaying the now-consumed refresh token and the session wedges until
    // the user manually clears cookies.
    expect(res.cookies.get(ROTATED.name)?.value).toBe(ROTATED.value);
  });

  it('carries the rotated token when redirecting an unauth user to /login', async () => {
    mockUser = null;
    // Even on the logged-out path getUser() may emit cookie writes (e.g.
    // clearing a dead session); those must not be dropped on the redirect.
    refreshedCookies = [{ ...ROTATED, value: 'cleared' }];

    const res = await proxy(new NextRequest('https://app.test/dashboard'));

    expect(res.status).toBe(307);
    expect(res.headers.get('location')).toContain('/login');
    expect(res.cookies.get(ROTATED.name)?.value).toBe('cleared');
  });

  it('redirects a CarryBee super admin with a legacy invite token to /join/<token>', async () => {
    mockUser = { id: 'user-1' };
    mockProfile = {
      is_active: true,
      force_password_change: false,
      carrybee_role: 'super_admin',
    };
    refreshedCookies = [ROTATED];

    const res = await proxy(
      new NextRequest('https://app.test/login?invite=abc123')
    );

    expect(res.headers.get('location')).toContain('/join/abc123');
    expect(res.cookies.get(ROTATED.name)?.value).toBe(ROTATED.value);
  });

  it('sends a first-login employee to the mandatory password-change page', async () => {
    mockUser = { id: 'employee-1', email: 'member@carrybee.com' };
    mockProfile = {
      is_active: true,
      force_password_change: true,
      carrybee_role: 'member',
    };

    const res = await proxy(new NextRequest('https://app.test/dashboard'));

    expect(res.status).toBe(307);
    expect(new URL(res.headers.get('location')!).pathname).toBe(
      '/change-password'
    );
  });

  it('blocks public signup and directs users to work-email login', async () => {
    const res = await proxy(new NextRequest('https://app.test/signup'));

    expect(res.status).toBe(307);
    expect(new URL(res.headers.get('location')!).pathname).toBe('/login');
  });

  it('passes through (no redirect) for a signed-in user on a protected page', async () => {
    mockUser = { id: 'user-1' };
    refreshedCookies = [ROTATED];

    const res = await proxy(new NextRequest('https://app.test/dashboard'));

    // No redirect — the normal NextResponse.next() already carries cookies.
    expect(res.headers.get('location')).toBeNull();
    expect(res.cookies.get(ROTATED.name)?.value).toBe(ROTATED.value);
  });

  it('returns 403 for the legacy account-join UI to non-super-admins', async () => {
    mockUser = { id: 'employee-1' };
    mockProfile = {
      is_active: true,
      force_password_change: false,
      carrybee_role: 'team_lead',
    };

    const res = await proxy(new NextRequest('https://app.test/join/legacy-token'));
    expect(res.status).toBe(307);
    expect(new URL(res.headers.get('location')!).pathname).toBe('/dashboard');
  });

  it('redirects signed-out visitors from legacy invitation URLs to login', async () => {
    const res = await proxy(new NextRequest('https://app.test/join/legacy-token'));
    expect(res.status).toBe(307);
    expect(new URL(res.headers.get('location')!).pathname).toBe('/login');
  });

  it('allows the legacy join route only for CarryBee super admins', async () => {
    mockUser = { id: 'root-user' };
    mockProfile = {
      is_active: true,
      force_password_change: false,
      carrybee_role: 'super_admin',
    };

    const res = await proxy(new NextRequest('https://app.test/join/legacy-token'));
    expect(res.status).toBe(200);
    expect(res.headers.get('location')).toBeNull();
  });
});

describe('proxy — every dashboard route requires a session', () => {
  // Read the route group rather than hard-coding a list, so a new page added
  // under src/app/(dashboard)/ fails here until it is added to
  // protectedPaths. /flows, /agents and /notifications were missed that way
  // and rendered a broken page to signed-out visitors instead of redirecting.
  const dashboardRoutes = readdirSync(join(__dirname, 'app', '(dashboard)'), {
    withFileTypes: true,
  })
    .filter((entry) => entry.isDirectory())
    .map((entry) => `/${entry.name}`);

  it('finds the dashboard route group', () => {
    expect(dashboardRoutes).toContain('/dashboard');
  });

  it.each(dashboardRoutes)(
    'redirects a signed-out visitor from %s to /login',
    async (route) => {
      mockUser = null;

      const res = await proxy(new NextRequest(`https://app.test${route}`));

      expect(res.status).toBe(307);
      expect(new URL(res.headers.get('location')!).pathname).toBe('/login');
    }
  );
});

describe('proxy — CarryBee profile gates on API and server-action requests', () => {
  const restrictedProfiles = [
    {
      name: 'mandatory password change',
      profile: {
        is_active: true,
        force_password_change: true,
        carrybee_role: 'member',
      },
    },
    {
      name: 'inactive account',
      profile: {
        is_active: false,
        force_password_change: false,
        carrybee_role: 'member',
      },
    },
  ];

  it.each(restrictedProfiles)(
    'returns 403 for $name on every browser-session API route',
    async ({ profile }) => {
      mockUser = { id: 'restricted-user' };
      mockProfile = profile;

      expect(browserSessionApiPaths.length).toBeGreaterThan(0);
      for (const path of browserSessionApiPaths) {
        const response = await proxy(
          new NextRequest(
            `https://app.test${concreteRoutePath(path)}`
          )
        );
        expect(response.status, `unexpected response for ${path}`).toBe(403);
      }
    }
  );

  it.each(restrictedProfiles)(
    'returns 403 for server actions when the profile has $name',
    async ({ profile }) => {
      mockUser = { id: 'restricted-user' };
      mockProfile = profile;

      const response = await proxy(
        new NextRequest('https://app.test/dashboard', {
          method: 'POST',
          headers: { 'next-action': 'action-hash' },
        })
      );

      expect(response.status).toBe(403);
      expect(await response.json()).toEqual({
        error: profile.is_active
          ? 'Change your password before using CarryBee CRM.'
          : 'This account is inactive.',
      });
    }
  );

  it.each(restrictedProfiles)(
    'lets the signed Meta webhook reach its signature validator for $name',
    async ({ profile }) => {
      mockUser = { id: 'restricted-user' };
      mockProfile = profile;

      const response = await proxy(
        new NextRequest('https://app.test/api/whatsapp/webhook', {
          method: 'POST',
        })
      );

      expect(response.status).toBe(200);
      expect(response.headers.get('location')).toBeNull();
    }
  );

  it.each(restrictedProfiles)(
    'lets Bearer-key /api/v1 requests reach requireApiKey for $name',
    async ({ profile }) => {
      mockUser = { id: 'restricted-user' };
      mockProfile = profile;

      const response = await proxy(
        new NextRequest('https://app.test/api/v1/contacts', {
          headers: { authorization: 'Bearer api-key-validated-by-route' },
        })
      );

      // The proxy only recognizes the independent-auth path. The route still
      // validates the API key and its scopes with requireApiKey.
      expect(response.status).toBe(200);
      expect(response.headers.get('location')).toBeNull();
    }
  );
});
