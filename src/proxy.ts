import { createServerClient } from '@supabase/ssr';
import { NextResponse, type NextRequest } from 'next/server';

export async function proxy(request: NextRequest) {
  let supabaseResponse = NextResponse.next({ request });

  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return request.cookies.getAll();
        },
        setAll(cookiesToSet) {
          cookiesToSet.forEach(({ name, value }) =>
            request.cookies.set(name, value)
          );
          supabaseResponse = NextResponse.next({ request });
          cookiesToSet.forEach(({ name, value, options }) =>
            supabaseResponse.cookies.set(name, value, options)
          );
        },
      },
    }
  );

  const {
    data: { user },
  } = await supabase.auth.getUser();

  // Preserve any refresh-token rotation on every branch that returns early.
  const withRefreshedCookies = <T extends NextResponse>(response: T): T => {
    supabaseResponse.cookies.getAll().forEach((cookie) => {
      response.cookies.set(cookie);
    });
    return response;
  };

  const pathname = request.nextUrl.pathname;
  const isApiRoute = pathname.startsWith('/api/');
  const isServerAction =
    request.method === 'POST' && request.headers.has('next-action');
  const isApiRequest = isApiRoute || isServerAction;
  // These paths use independent credentials rather than the browser session:
  // Meta's webhook route verifies its request signature, while /api/v1 handlers
  // validate Bearer API keys with requireApiKey. A Bearer header only skips the
  // browser-profile gate here; each handler must still validate the key.
  const isSignedMetaWebhook = pathname === '/api/whatsapp/webhook';
  const isBearerApiRequest =
    (pathname === '/api/v1' || pathname.startsWith('/api/v1/')) &&
    /^Bearer\s+\S+/i.test(request.headers.get('authorization') ?? '');
  const hasIndependentApiAuth = isSignedMetaWebhook || isBearerApiRequest;
  const isLegacyInvitationRoute =
    pathname === '/join' ||
    pathname.startsWith('/join/') ||
    pathname === '/api/invitations' ||
    pathname.startsWith('/api/invitations/');
  let isCarryBeeSuperAdmin = false;

  // Public self-registration is disabled for the CarryBee deployment.
  // Accounts are provisioned from the trusted roster / admin workflow only.
  if (pathname === '/signup' || pathname.startsWith('/signup/')) {
    const url = request.nextUrl.clone();
    url.pathname = '/login';
    url.search = '';
    return withRefreshedCookies(NextResponse.redirect(url));
  }

  if (user) {
    const { data: profile } = await supabase
      .from('profiles')
      .select('is_active, force_password_change, carrybee_role')
      .eq('user_id', user.id)
      .maybeSingle();

    isCarryBeeSuperAdmin = profile?.carrybee_role === 'super_admin';
    if (isLegacyInvitationRoute && !isCarryBeeSuperAdmin) {
      if (isApiRoute) {
        return withRefreshedCookies(
          NextResponse.json(
            { error: 'Legacy account invitations are disabled for this account.' },
            { status: 403 }
          )
        );
      }
      const url = request.nextUrl.clone();
      url.pathname = '/dashboard';
      url.search = '';
      return withRefreshedCookies(NextResponse.redirect(url));
    }

    if (
      profile &&
      profile.is_active === false &&
      !hasIndependentApiAuth
    ) {
      if (isApiRequest) {
        return withRefreshedCookies(
          NextResponse.json(
            { error: 'This account is inactive.' },
            { status: 403 }
          )
        );
      }
      const url = request.nextUrl.clone();
      url.pathname = '/login';
      url.search = '?error=account_inactive';
      return withRefreshedCookies(NextResponse.redirect(url));
    }

    const passwordChangeAllowed =
      pathname === '/change-password' ||
      pathname === '/reset-password' ||
      pathname === '/auth/callback';
    if (
      profile?.force_password_change &&
      !passwordChangeAllowed &&
      !hasIndependentApiAuth
    ) {
      if (isApiRequest) {
        return withRefreshedCookies(
          NextResponse.json(
            { error: 'Change your password before using CarryBee CRM.' },
            { status: 403 }
          )
        );
      }
      const url = request.nextUrl.clone();
      url.pathname = '/change-password';
      url.search = '';
      return withRefreshedCookies(NextResponse.redirect(url));
    }
  }

  if (isLegacyInvitationRoute && !user) {
    if (isApiRoute) {
      return withRefreshedCookies(
        NextResponse.json(
          { error: 'Legacy account invitations are disabled for this account.' },
          { status: 403 }
        )
      );
    }
    const url = request.nextUrl.clone();
    url.pathname = '/login';
    url.search = '';
    return withRefreshedCookies(NextResponse.redirect(url));
  }

  // getUser() transparently refreshes an expired access token. The helper
  // above ensures those rotated cookies survive redirects and JSON denials.

  // Auth pages - redirect to dashboard if already logged in.
  // Exception: when an invite token is in the query string we
  // send the already-signed-in user to /join/<token> instead so
  // they can accept the invitation in one click. Without this,
  // a forwarded invite link to someone who's already signed in
  // would silently drop them on /dashboard.
  if (
    user &&
    (request.nextUrl.pathname === '/login' ||
      request.nextUrl.pathname === '/signup' ||
      request.nextUrl.pathname === '/forgot-password')
  ) {
    const url = request.nextUrl.clone();
    const inviteToken = request.nextUrl.searchParams.get('invite');
    if (
      inviteToken &&
      (request.nextUrl.pathname === '/login' ||
        request.nextUrl.pathname === '/signup')
    ) {
      url.pathname = `/join/${encodeURIComponent(inviteToken)}`;
      url.search = '';
    } else {
      url.pathname = '/dashboard';
      url.search = '';
    }
    return withRefreshedCookies(NextResponse.redirect(url));
  }

  // Protected pages - redirect to login if not authenticated
  // Every top-level route under src/app/(dashboard)/ belongs here —
  // proxy.test.ts reads that directory and fails on a missing one.
  const protectedPaths = [
    '/dashboard',
    '/inbox',
    '/contacts',
    '/pipelines',
    '/broadcasts',
    '/automations',
    '/flows',
    '/agents',
    '/notifications',
    '/settings',
  ];
  if (
    !user &&
    protectedPaths.some((path) => request.nextUrl.pathname.startsWith(path))
  ) {
    const url = request.nextUrl.clone();
    url.pathname = '/login';
    return withRefreshedCookies(NextResponse.redirect(url));
  }

  // API routes that need auth (not webhooks)
  if (
    !user &&
    request.nextUrl.pathname.startsWith('/api/whatsapp/') &&
    !request.nextUrl.pathname.includes('/webhook')
  ) {
    return withRefreshedCookies(
      NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
    );
  }

  return supabaseResponse;
}

export const config = {
  matcher: [
    '/((?!_next/static|_next/image|favicon.ico|.*\\.(?:svg|png|jpg|jpeg|gif|webp)$).*)',
  ],
};
