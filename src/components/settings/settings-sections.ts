import {
  Coins,
  FileText,
  Inbox,
  KeyRound,
  LayoutGrid,
  Palette,
  PlugZap,
  Sheet,
  Shield,
  Tags,
  User,
  UsersRound,
  Zap,
  type LucideIcon,
} from 'lucide-react';

/**
 * Settings information architecture for the redesigned page.
 *
 * The flat tab strip became a grouped left rail with a new Overview
 * landing. The URL query param stays `?tab=` (deep-linkable, and it
 * keeps the existing links in sidebar.tsx / header.tsx working) — we
 * just map the old values onto the new sections.
 */
export const SETTINGS_SECTIONS = [
  'overview',
  'profile',
  'security',
  'appearance',
  'whatsapp',
  'templates',
  'quick-replies',
  'inbox',
  'fields',
  'deals',
  'members',
  'roster',
  'api',
] as const;

export type SettingsSection = (typeof SETTINGS_SECTIONS)[number];

export const DEFAULT_SECTION: SettingsSection = 'overview';

/** Rail grouping. `adminOnly` items are hidden for non-admins. */
export interface SectionMeta {
  id: SettingsSection;
  label: string;
  icon: LucideIcon;
  group: 'top' | 'account' | 'workspace';
}

export const SECTION_META: Record<SettingsSection, SectionMeta> = {
  overview: { id: 'overview', label: 'Overview', icon: LayoutGrid, group: 'top' },
  profile: { id: 'profile', label: 'Your profile', icon: User, group: 'account' },
  security: { id: 'security', label: 'Login & security', icon: Shield, group: 'account' },
  appearance: { id: 'appearance', label: 'Appearance', icon: Palette, group: 'account' },
  whatsapp: { id: 'whatsapp', label: 'WhatsApp', icon: PlugZap, group: 'workspace' },
  templates: { id: 'templates', label: 'Templates', icon: FileText, group: 'workspace' },
  'quick-replies': { id: 'quick-replies', label: 'Quick replies', icon: Zap, group: 'workspace' },
  inbox: { id: 'inbox', label: 'Inbox', icon: Inbox, group: 'workspace' },
  fields: { id: 'fields', label: 'Fields & tags', icon: Tags, group: 'workspace' },
  deals: { id: 'deals', label: 'Deals & currency', icon: Coins, group: 'workspace' },
  members: { id: 'members', label: 'Team members', icon: UsersRound, group: 'workspace' },
  roster: { id: 'roster', label: 'Roster', icon: Sheet, group: 'workspace' },
  api: { id: 'api', label: 'API keys', icon: KeyRound, group: 'workspace' },
};

/**
 * Workspace sections an admin (team lead) manages: channel config,
 * templates, inbox tuning, the data model, currency, API keys and the
 * Team members roster (server-side scoped to the members under the
 * teams they lead). Members and viewers only ever see their own
 * account sections (overview / profile / security / appearance).
 */
export const ADMIN_SECTIONS: readonly SettingsSection[] = [
  'whatsapp',
  'templates',
  'quick-replies',
  'inbox',
  'fields',
  'deals',
  'members',
  'api',
];

/**
 * Sections that require a CarryBee super admin — hidden from the rail
 * and redirected to Overview when deep-linked by anyone else. The API
 * routes behind them re-check server-side (requireCarryBeeSuperAdmin).
 */
export const SUPER_ADMIN_SECTIONS: readonly SettingsSection[] = [
  'roster',
];

/**
 * Sections hidden from a given CarryBee role (`profiles.carrybee_role`;
 * a missing or unknown role behaves like the most restrictive tier):
 *
 * - `super_admin` → nothing hidden (every option visible)
 * - `team_lead`   → super-admin sections only (admin options minus roster)
 * - `member` / `viewer` → admin + super-admin sections
 */
export function hiddenSettingsSections(
  carrybeeRole: string | null | undefined
): readonly SettingsSection[] {
  if (carrybeeRole === 'super_admin') return [];
  if (carrybeeRole === 'team_lead') return SUPER_ADMIN_SECTIONS;
  return [...ADMIN_SECTIONS, ...SUPER_ADMIN_SECTIONS];
}

/** Restricted sections deep-linked by an under-privileged role land on Overview. */
export function guardSection(
  section: SettingsSection,
  carrybeeRole: string | null | undefined
): SettingsSection {
  return hiddenSettingsSections(carrybeeRole).includes(section)
    ? DEFAULT_SECTION
    : section;
}

export const RAIL_GROUPS: { label: string | null; group: SectionMeta['group'] }[] = [
  { label: null, group: 'top' },
  { label: 'Account', group: 'account' },
  { label: 'Workspace', group: 'workspace' },
];

function isSection(value: string | null): value is SettingsSection {
  return !!value && (SETTINGS_SECTIONS as readonly string[]).includes(value);
}

/**
 * Resolve a raw `?tab=` value to a section. Legacy tabs from the old
 * flat layout collapse onto their new home (Tags + Custom fields → the
 * merged "Fields & tags" section). Anything unknown falls back to the
 * Overview landing.
 */
export function resolveSection(raw: string | null): SettingsSection {
  if (raw === 'tags' || raw === 'custom-fields') return 'fields';
  if (isSection(raw)) return raw;
  return DEFAULT_SECTION;
}
