import type { CarryBeeRole } from './roster';

/**
 * Sheet upload configuration shared by the CLI seeder and the admin
 * "Roster" screen. Kept separate from parsing so tests can drive the
 * parser with synthetic fixtures (see roster.test.ts).
 */

/** The single domain the roster accepts, lowercase, without '@'. */
export const ROSTER_EMAIL_DOMAIN = 'carrybee.com';

/**
 * Team-name aliases applied after trimming and whitespace/case
 * normalisation (key = normalised lowercase name). Unknown teams stay
 * untouched and are created on apply. Extend here when the sheet uses a
 * label that differs from the canonical teams.name.
 */
export const TEAM_ALIASES: Record<string, string> = {
  'key account management': 'KAM team',
};

/**
 * EPIDs that are placeholders (e.g. a to-be-filled CL-1234). These only
 * produce a warning — the value is reported as-is and never promoted to
 * the profile — but the pattern must be configured here rather than
 * guessed in the parser.
 */
export const PLACEHOLDER_EPID_PATTERN = /^CL-\d{4}$/i;

/** Designation / Role text accepted by the sheet parser, lowercase. */
export const SHEET_DESIGNATIONS: Record<string, CarryBeeRole> = {
  'head of business': 'super_admin',
  'super admin': 'super_admin',
  'team lead': 'team_lead',
  member: 'member',
  viewer: 'viewer',
};

/** Role-text fallbacks when the Designation column is not recognised. */
export const SHEET_ROLE_TEXT: Record<string, CarryBeeRole> = {
  'super admin': 'super_admin',
  viewer: 'viewer',
  member: 'member',
};

/** Role texts that end a sales designation such as "Corporate Sales Lead". */
export const SHEET_LEAD_ROLE_SUFFIXES = ['team lead', 'lead'];
