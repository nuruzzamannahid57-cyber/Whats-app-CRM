import { describe, expect, it } from 'vitest';

import { isPasswordLoginEnabled } from './login-flags';

describe('isPasswordLoginEnabled', () => {
  it('hides the password form by default (Google-only login)', () => {
    expect(isPasswordLoginEnabled(undefined)).toBe(false);
    expect(isPasswordLoginEnabled(null)).toBe(false);
    expect(isPasswordLoginEnabled('')).toBe(false);
    expect(isPasswordLoginEnabled('false')).toBe(false);
    expect(isPasswordLoginEnabled('0')).toBe(false);
  });

  it('enables the break-glass password form only for "true"', () => {
    expect(isPasswordLoginEnabled('true')).toBe(true);
    expect(isPasswordLoginEnabled('TRUE')).toBe(true);
    expect(isPasswordLoginEnabled(' true ')).toBe(true);
  });
});
