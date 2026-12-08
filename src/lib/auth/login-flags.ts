/**
 * Break-glass flag for the legacy email + password form.
 *
 * Google sign-in is the only login path by default; the password form
 * stays hidden unless NEXT_PUBLIC_ENABLE_PASSWORD_LOGIN=true is set on the
 * deployment (used to recover access if Google OAuth is misconfigured).
 * Read through this helper so the default is asserted in tests.
 */
export function isPasswordLoginEnabled(raw?: string | null): boolean {
  return (raw ?? '').trim().toLowerCase() === 'true';
}
