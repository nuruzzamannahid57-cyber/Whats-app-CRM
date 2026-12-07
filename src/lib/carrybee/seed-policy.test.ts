import { describe, expect, it } from 'vitest';
import {
  getProfileGatePatch,
  getProfileReactivationPatch,
} from './seed-policy';

describe('roster seeder password-gate policy', () => {
  it('sets the password gate for newly invited accounts only', () => {
    expect(
      getProfileGatePatch({ newlyInvited: true, resetPasswordFlag: false })
    ).toEqual({ is_active: true, force_password_change: true });
  });

  it('leaves an existing employee’s active and password flags untouched', () => {
    expect(
      getProfileGatePatch({ newlyInvited: false, resetPasswordFlag: false })
    ).toEqual({});
  });

  it('can explicitly re-enable the password gate for one roster identity', () => {
    expect(
      getProfileGatePatch({ newlyInvited: false, resetPasswordFlag: true })
    ).toEqual({ force_password_change: true });
  });

  it('reactivates only the active flag and leaves password state unchanged', () => {
    expect(getProfileReactivationPatch(true)).toEqual({ is_active: true });
    expect(getProfileReactivationPatch(false)).toEqual({});
  });
});
