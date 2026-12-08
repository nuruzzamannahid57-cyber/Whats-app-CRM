import { describe, expect, it } from 'vitest';

import {
  DEFAULT_SECTION,
  guardSection,
  hiddenSettingsSections,
  resolveSection,
} from './settings-sections';

describe('roster section gating', () => {
  it('hides members + roster from non-super-admins', () => {
    expect(hiddenSettingsSections(false)).toEqual(['members', 'roster']);
    expect(hiddenSettingsSections(true)).toEqual([]);
  });

  it('redirects a non-super-admin deep link to the overview', () => {
    expect(guardSection('roster', false)).toBe(DEFAULT_SECTION);
    expect(guardSection('members', false)).toBe(DEFAULT_SECTION);
    expect(guardSection('roster', true)).toBe('roster');
    expect(guardSection('members', true)).toBe('members');
    // Unrestricted sections pass through for everyone.
    expect(guardSection('profile', false)).toBe('profile');
  });

  it('resolves the roster tab from the URL', () => {
    expect(resolveSection('roster')).toBe('roster');
    expect(resolveSection(null)).toBe(DEFAULT_SECTION);
  });
});
