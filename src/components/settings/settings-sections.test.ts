import { describe, expect, it } from 'vitest';

import {
  ADMIN_SECTIONS,
  DEFAULT_SECTION,
  SUPER_ADMIN_SECTIONS,
  guardSection,
  hiddenSettingsSections,
  resolveSection,
} from './settings-sections';

describe('settings section role gating', () => {
  it('hides nothing from a super admin', () => {
    expect(hiddenSettingsSections('super_admin')).toEqual([]);
  });

  it('hides only the roster from a team lead (admin)', () => {
    expect(hiddenSettingsSections('team_lead')).toEqual(['roster']);
    // Admin options — including Team members — stay visible for the
    // middle tier (the members API scopes the list to their teams).
    for (const section of ADMIN_SECTIONS) {
      expect(hiddenSettingsSections('team_lead')).not.toContain(section);
    }
  });

  it('hides admin + super-admin sections from members and viewers', () => {
    for (const role of ['member', 'viewer', null, undefined, 'unknown-role']) {
      const hidden = hiddenSettingsSections(role);
      for (const section of ADMIN_SECTIONS) expect(hidden).toContain(section);
      for (const section of SUPER_ADMIN_SECTIONS) expect(hidden).toContain(section);
      // Personal sections always stay visible.
      for (const section of ['overview', 'profile', 'security', 'appearance']) {
        expect(hidden).not.toContain(section);
      }
    }
  });

  it('redirects restricted deep links to the overview', () => {
    // Super admin may deep-link anywhere.
    expect(guardSection('roster', 'super_admin')).toBe('roster');
    expect(guardSection('members', 'super_admin')).toBe('members');
    expect(guardSection('whatsapp', 'super_admin')).toBe('whatsapp');
    // Team lead: admin options (incl. members) yes, roster no.
    expect(guardSection('whatsapp', 'team_lead')).toBe('whatsapp');
    expect(guardSection('members', 'team_lead')).toBe('members');
    expect(guardSection('roster', 'team_lead')).toBe(DEFAULT_SECTION);
    // Member: personal sections yes, everything restricted no.
    expect(guardSection('profile', 'member')).toBe('profile');
    expect(guardSection('whatsapp', 'member')).toBe(DEFAULT_SECTION);
    expect(guardSection('members', 'member')).toBe(DEFAULT_SECTION);
    expect(guardSection('api', 'member')).toBe(DEFAULT_SECTION);
    expect(guardSection('roster', 'member')).toBe(DEFAULT_SECTION);
    expect(guardSection('members', null)).toBe(DEFAULT_SECTION);
  });

  it('resolves the roster tab from the URL', () => {
    expect(resolveSection('roster')).toBe('roster');
    expect(resolveSection(null)).toBe(DEFAULT_SECTION);
  });
});
