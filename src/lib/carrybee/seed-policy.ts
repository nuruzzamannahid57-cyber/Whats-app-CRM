export interface ProfileGatePatch {
  is_active?: boolean;
  force_password_change?: boolean;
}

/** Keep existing employees' account gates stable during routine roster syncs. */
export function getProfileGatePatch(input: {
  newlyInvited: boolean;
  resetPasswordFlag: boolean;
}): ProfileGatePatch {
  if (input.newlyInvited) {
    return { is_active: true, force_password_change: true };
  }
  return input.resetPasswordFlag ? { force_password_change: true } : {};
}

/** Reactivation is opt-in per employee and must not alter password state. */
export function getProfileReactivationPatch(reactivate: boolean): ProfileGatePatch {
  return reactivate ? { is_active: true } : {};
}
