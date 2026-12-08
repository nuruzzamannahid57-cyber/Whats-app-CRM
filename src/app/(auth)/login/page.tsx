'use client';

import { Suspense, useState } from 'react';
import { useSearchParams } from 'next/navigation';
import Link from 'next/link';
import Image from 'next/image';
import { useTranslations } from 'next-intl';
import { createClient } from '@/lib/supabase/client';
import { isPasswordLoginEnabled } from '@/lib/auth/login-flags';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from '@/components/ui/card';

// `useSearchParams` opts the component out of static prerendering
// unless it sits under a Suspense boundary. We split the form into
// a child component so the outer page can prerender the chrome
// (background, card frame) while the form hydrates with the query
// string on the client.
export default function LoginPage() {
  return (
    <Suspense fallback={null}>
      <LoginPageInner />
    </Suspense>
  );
}

function LoginPageInner() {
  const searchParams = useSearchParams();
  // Forwarded from `/join/<token>` when the visitor already has an
  // account. After a successful sign-in we send them to the join
  // page to accept rather than to /dashboard.
  const inviteToken = searchParams.get('invite');
  const t = useTranslations('LoginPage');
  // Set by /auth/callback when an emailed link (confirmation, password
  // reset) could not be turned into a session — or when the database
  // guard rejected the sign-up ("not on the CarryBee CRM roster") —
  // see src/lib/auth/callback.ts.
  const linkError = searchParams.get('error');
  const linkErrorMessage =
    linkError === 'link_expired'
      ? t('linkExpired')
      : linkError === 'link_invalid'
        ? t('linkInvalid')
        : linkError === 'not_on_roster'
          ? t('notOnRoster')
          : linkError === 'account_inactive'
            ? 'Your CarryBee CRM access is inactive. Contact your administrator.'
            : null;

  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const supabase = createClient();

  // Google sign-in is the default path; the password form is a
  // break-glass option kept hidden unless explicitly enabled on the
  // deployment (NEXT_PUBLIC_ENABLE_PASSWORD_LOGIN=true).
  const passwordLoginEnabled = isPasswordLoginEnabled(
    process.env.NEXT_PUBLIC_ENABLE_PASSWORD_LOGIN
  );

  const handleGoogleLogin = async () => {
    setError(null);
    setLoading(true);
    // `next` rides along in the callback URL so an invited user who
    // signs in with Google still lands on /join/<token>. The callback
    // only forwards same-origin paths (safeNextPath).
    const callback = new URL('/auth/callback', window.location.origin);
    if (inviteToken) {
      callback.searchParams.set('next', `/join/${encodeURIComponent(inviteToken)}`);
    }
    const { error: oauthError } = await supabase.auth.signInWithOAuth({
      provider: 'google',
      options: {
        redirectTo: callback.toString(),
        // `hd` is a UI hint only (Google's account chooser may filter
        // to Workspace accounts); authorization is enforced server-side
        // by the handle_new_user guard, never by this claim.
        queryParams: { hd: 'carrybee.com', prompt: 'select_account' },
      },
    });
    if (oauthError) {
      setError(oauthError.message);
      setLoading(false);
    }
    // On success Supabase navigates away to Google's consent screen.
  };

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault();
    setError(null);
    const normalizedEmail = email.trim().toLowerCase();
    if (!/^[^\s@]+@carrybee\.com$/.test(normalizedEmail)) {
      setError('Use your pre-provisioned @carrybee.com work email.');
      return;
    }
    setLoading(true);

    const { error } = await supabase.auth.signInWithPassword({
      email: normalizedEmail,
      password,
    });

    if (error) {
      setError(error.message);
      setLoading(false);
      return;
    }

    // Full-page navigation (not router.push) so the browser issues a
    // fresh top-level request that carries the just-written Supabase
    // auth cookies to the middleware gating /dashboard. A soft
    // client-side navigation can reach the protected route before the
    // server observes the new session, so the middleware bounces it
    // back to /login — which looks like the page "just refreshing"
    // instead of signing in (issue #365). Mirrors the deliberate full
    // reload the invite-accept flow already uses in join/[token].
    const destination = inviteToken
      ? `/join/${encodeURIComponent(inviteToken)}`
      : '/dashboard';
    window.location.href = destination;
  };

  return (
    <div className="bg-background flex min-h-screen items-center justify-center px-4">
      <Card className="border-border bg-card w-full max-w-md">
        <CardHeader className="items-center text-center">
          <Image
            src="/carrybee-logo.svg"
            alt="CarryBee Express"
            width={240}
            height={64}
            priority
            className="mb-2 h-16 w-auto"
          />
          <CardTitle className="text-foreground text-xl">
            {inviteToken ? t('titleAccept') : t('titleWelcome')}
          </CardTitle>
          <CardDescription className="text-muted-foreground">
            {inviteToken ? t('descAccept') : t('descWelcome')}
          </CardDescription>
        </CardHeader>
        <CardContent>
          {/* Error/warning boxes sit outside the forms so they stay
              visible whether the failure came from Google or from the
              break-glass password form. */}
          {linkErrorMessage && !error && (
            <div className="mb-4 rounded-lg border border-amber-500/20 bg-amber-500/10 px-4 py-3 text-sm text-amber-300">
              {linkErrorMessage}
            </div>
          )}
          {error && (
            <div className="mb-4 rounded-lg border border-red-500/20 bg-red-500/10 px-4 py-3 text-sm text-red-400">
              {error}
            </div>
          )}

          <div className="flex flex-col gap-4">
            <Button
              type="button"
              onClick={handleGoogleLogin}
              disabled={loading}
              className="bg-primary text-primary-foreground hover:bg-primary/90 h-10 w-full disabled:opacity-50"
            >
              {t('googleSignIn')}
            </Button>

            {passwordLoginEnabled && (
              <form onSubmit={handleLogin} className="flex flex-col gap-4">
                <div className="flex flex-col gap-2">
                  <Label htmlFor="email" className="text-muted-foreground">
                    {t('emailLabel')}
                  </Label>
                  <Input
                    id="email"
                    type="email"
                    placeholder="name@carrybee.com"
                    value={email}
                    onChange={(e) => setEmail(e.target.value)}
                    required
                    className="border-border bg-muted text-foreground placeholder:text-muted-foreground focus-visible:border-primary focus-visible:ring-primary/20"
                  />
                </div>

                <div className="flex flex-col gap-2">
                  <Label htmlFor="password" className="text-muted-foreground">
                    {t('passwordLabel')}
                  </Label>
                  <Input
                    id="password"
                    type="password"
                    placeholder={t('passwordPlaceholder')}
                    value={password}
                    onChange={(e) => setPassword(e.target.value)}
                    required
                    className="border-border bg-muted text-foreground placeholder:text-muted-foreground focus-visible:border-primary focus-visible:ring-primary/20"
                  />
                  {/* Below the input so Tab goes email -> password -> link. */}
                  <Link
                    href="/forgot-password"
                    className="text-primary hover:text-primary/80 self-end text-sm"
                  >
                    {t('forgotPassword')}
                  </Link>
                </div>

                <Button
                  type="submit"
                  disabled={loading}
                  className="bg-primary text-primary-foreground hover:bg-primary/90 mt-2 h-10 w-full disabled:opacity-50"
                >
                  {loading ? t('signingIn') : t('signIn')}
                </Button>
              </form>
            )}
          </div>

          <p className="text-muted-foreground mt-6 text-center text-sm">
            CarryBee employees only. Contact your administrator if you need
            access.
          </p>
        </CardContent>
      </Card>
    </div>
  );
}
