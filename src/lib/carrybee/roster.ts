import {
  PLACEHOLDER_EPID_PATTERN,
  ROSTER_EMAIL_DOMAIN,
  SHEET_DESIGNATIONS,
  SHEET_LEAD_ROLE_SUFFIXES,
  SHEET_ROLE_TEXT,
  TEAM_ALIASES,
} from './roster-config';

export type CarryBeeTeamRole = 'team_lead' | 'member';
export type CarryBeeRole = 'super_admin' | CarryBeeTeamRole | 'viewer';

export interface RosterEntry {
  team: string;
  fullName: string;
  email: string;
  epid: string | null;
  designation: string;
  role: CarryBeeRole;
}

export interface RosterUser extends Omit<RosterEntry, 'team'> {
  teams: Array<{ name: string; role: CarryBeeTeamRole }>;
}

/** One physical CSV row with its 1-based sheet row number. */
export interface CsvRow {
  row: number;
  cells: string[];
}

/** Result of the tolerant sheet parser: issues are collected, never thrown. */
export interface SheetRosterParseResult {
  users: RosterUser[];
  warnings: string[];
  errors: string[];
}

export interface SheetRosterOptions {
  /** Allowed email domain, lowercase without '@'. Defaults to carrybee.com. */
  emailDomain?: string;
}

/** Trim and collapse internal whitespace (the sheet's normalisation). */
export function normalizeWs(value: string): string {
  return value.trim().replace(/\s+/g, ' ');
}

/**
 * Normalise a team name: trim, collapse whitespace, then apply the
 * configured alias map (e.g. "Key Account Management" -> "KAM team").
 * Names without an alias keep their original casing.
 */
export function normalizeTeamName(name: string): string {
  const normalized = normalizeWs(name);
  return TEAM_ALIASES[normalized.toLowerCase()] ?? normalized;
}

/**
 * Split a CSV source into physical rows with their 1-based row numbers,
 * honouring double-quoted values (quotes may span newlines). Every line is
 * returned, including blank ones, so row numbers in parser messages always
 * match the source sheet.
 */
export function parseCsvRows(source: string): CsvRow[] {
  const rows: CsvRow[] = [];
  let cells: string[] = [];
  let cell = '';
  let quoted = false;
  let rowNumber = 1;

  const pushRow = () => {
    cells.push(cell);
    rows.push({ row: rowNumber, cells });
    rowNumber += 1;
    cells = [];
    cell = '';
  };

  for (let index = 0; index < source.length; index += 1) {
    const character = source[index];
    if (quoted) {
      if (character === '"' && source[index + 1] === '"') {
        cell += '"';
        index += 1;
      } else if (character === '"') {
        quoted = false;
      } else {
        cell += character;
      }
    } else if (character === '"' && cell.length === 0) {
      quoted = true;
    } else if (character === ',') {
      cells.push(cell);
      cell = '';
    } else if (character === '\n' || character === '\r') {
      if (character === '\r' && source[index + 1] === '\n') index += 1;
      pushRow();
    } else {
      cell += character;
    }
  }

  if (quoted) throw new Error('Roster CSV has an unterminated quoted value');
  if (cells.length > 0 || cell.length > 0) pushRow();
  return rows;
}

/** Parse CSV while honoring quoted fields and escaped quotes. */
export function parseCsv(source: string): string[][] {
  return parseCsvRows(source)
    .filter((row) => row.cells.some((value) => value.trim() !== ''))
    .map((row) => row.cells);
}

/**
 * Map a sheet row's Designation (first) and Role text (fallback) to a
 * carrybee_role. Returns an error reason instead of a silent default when
 * neither column is recognised.
 */
export function mapSheetRole(
  designationValue: string,
  roleValue: string,
): { role: CarryBeeRole } | { error: string } {
  const designation = normalizeWs(designationValue).toLowerCase();
  const roleText = normalizeWs(roleValue).toLowerCase();

  const fromDesignation = SHEET_DESIGNATIONS[designation];
  if (fromDesignation) return { role: fromDesignation };

  const fromRoleText = SHEET_ROLE_TEXT[roleText];
  if (fromRoleText) return { role: fromRoleText };

  if (
    roleText !== '' &&
    SHEET_LEAD_ROLE_SUFFIXES.some((suffix) => roleText.endsWith(suffix))
  ) {
    return { role: 'team_lead' };
  }

  if (designation === '' && roleText === '') {
    return { error: 'missing designation and role' };
  }
  return {
    error: `unknown role from designation "${designationValue.trim()}" and role "${roleValue.trim()}"`,
  };
}

export function parseTeamRoster(source: string): RosterUser[] {
  const [header, ...rows] = parseCsv(source);
  const expected = [
    'team',
    'full_name',
    'email',
    'epid',
    'designation',
    'role',
  ];
  if (!header || expected.some((column, index) => header[index] !== column)) {
    throw new Error(`Roster CSV header must be: ${expected.join(',')}`);
  }

  const users = new Map<string, RosterUser>();
  for (const [rowIndex, columns] of rows.entries()) {
    if (columns.length !== expected.length) {
      throw new Error(`Roster row ${rowIndex + 2} must have 6 columns`);
    }
    const [
      teamValue,
      fullNameValue,
      emailValue,
      epidValue,
      designationValue,
      roleValue,
    ] = columns;
    const team = normalizeTeamName(teamValue);
    const fullName = fullNameValue.trim();
    const email = emailValue.trim().toLowerCase();
    const epid = epidValue.trim() || null;
    const designation = designationValue.trim();
    const role = roleValue.trim() as CarryBeeRole;
    if (
      !team ||
      !fullName ||
      !designation ||
      !/^[^\s@]+@carrybee\.com$/.test(email)
    ) {
      throw new Error(
        `Roster row ${rowIndex + 2} has missing fields or a non-CarryBee email`
      );
    }
    if (!['super_admin', 'team_lead', 'member', 'viewer'].includes(role)) {
      throw new Error(
        `Roster row ${rowIndex + 2} has an unsupported role: ${role}`
      );
    }
    const existing = users.get(email);
    if (existing) {
      if (existing.fullName !== fullName || existing.role !== role) {
        throw new Error(`Conflicting duplicate roster identity for ${email}`);
      }
      if (epid && existing.epid && epid !== existing.epid) {
        throw new Error(`Conflicting EPIDs for ${email}`);
      }
      if (epid) existing.epid = epid;
      if (
        role !== 'super_admin' &&
        !existing.teams.some((entry) => entry.name === team)
      ) {
        existing.teams.push({ name: team, role: role as CarryBeeTeamRole });
      }
      continue;
    }

    users.set(email, {
      fullName,
      email,
      epid,
      designation,
      role,
      teams:
        role === 'super_admin'
          ? []
          : [{ name: team, role: role as CarryBeeTeamRole }],
    });
  }

  const parsedUsers = [...users.values()];
  const superAdminCount = parsedUsers.filter(
    (user) => user.role === 'super_admin'
  ).length;
  if (superAdminCount !== 1) {
    throw new Error(`Roster must contain exactly one super_admin; found ${superAdminCount}`);
  }

  const epidOwner = new Map<string, string>();
  for (const user of parsedUsers) {
    if (!user.epid) continue;
    const existingEmail = epidOwner.get(user.epid);
    if (existingEmail && existingEmail !== user.email) {
      throw new Error(`EPID ${user.epid} is assigned to multiple employees`);
    }
    epidOwner.set(user.epid, user.email);
  }

  const teams = new Map<string, boolean>();
  for (const user of parsedUsers) {
    for (const team of user.teams) {
      teams.set(team.name, teams.get(team.name) || team.role === 'team_lead');
    }
  }
  const teamsWithoutLeads = [...teams.entries()]
    .filter(([, hasLead]) => !hasLead)
    .map(([name]) => name);
  if (teamsWithoutLeads.length) {
    throw new Error(
      `Every team must have at least one team_lead; missing for: ${teamsWithoutLeads.join(', ')}`
    );
  }

  return parsedUsers;
}

/**
 * Tolerant parser for the Google Sheet export (the view-only roster sheet).
 * Mirrors the sheet exactly: two leading empty rows, a header row whose
 * cells G–H are junk, team names only on the first row of each block
 * (blank = carry down), Designation first then Role text for roles, and
 * duplicate emails merged into one user with all their teams.
 *
 * All issues are collected with their sheet row number instead of thrown,
 * so the admin screen can show every problem at once. Emails are
 * lower-cased; unknown teams are kept as written (created on apply).
 */
export function parseSheetRoster(
  source: string,
  options: SheetRosterOptions = {}
): SheetRosterParseResult {
  return parseSheetRows(parseCsvRows(source), options);
}

/** Sheet-parser entry point for already-split rows (used by tests). */
export function parseSheetRows(
  rows: CsvRow[],
  options: SheetRosterOptions = {}
): SheetRosterParseResult {
  const domain = (options.emailDomain ?? ROSTER_EMAIL_DOMAIN).toLowerCase();
  const warnings: string[] = [];
  const errors: string[] = [];

  const headerIndex = rows.findIndex(
    (row) => normalizeWs(row.cells[0] ?? '').toLowerCase() === 'team name'
  );
  if (headerIndex === -1) {
    return { users: [], warnings, errors: ['Sheet header row "Team Name" not found'] };
  }

  const header = rows[headerIndex].cells;
  const expectedLabels: Array<[number, string]> = [
    [1, 'name'],
    [2, 'designation'],
    [3, 'mail'],
    [4, 'epid'],
    [5, 'role'],
  ];
  for (const [column, label] of expectedLabels) {
    if (!normalizeWs(header[column] ?? '').toLowerCase().includes(label)) {
      errors.push(
        `Row ${rows[headerIndex].row}: expected column ${column + 1} to be "${label}"`
      );
    }
  }
  if (errors.length > 0) return { users: [], warnings, errors };

  interface Draft {
    fullName: string;
    email: string;
    epid: string | null;
    designation: string;
    role: CarryBeeRole;
    teams: Array<{ name: string; role: CarryBeeTeamRole }>;
  }

  const drafts = new Map<string, Draft>();
  let lastTeam = '';

  for (const { row, cells } of rows.slice(headerIndex + 1)) {
    const [
      teamValue,
      fullNameValue,
      designationValue,
      emailValue,
      epidValue,
      roleValue,
    ] = [0, 1, 2, 3, 4, 5].map((index) => normalizeWs(cells[index] ?? ''));

    if (
      teamValue === '' &&
      fullNameValue === '' &&
      designationValue === '' &&
      emailValue === '' &&
      epidValue === '' &&
      roleValue === ''
    ) {
      continue; // blank row (or junk beyond column F)
    }

    if (teamValue !== '') lastTeam = normalizeTeamName(teamValue);
    const team = lastTeam;
    const fullName = fullNameValue;
    const email = emailValue.toLowerCase();
    const epid = epidValue || null;
    const designation = designationValue;

    if (!team) {
      errors.push(`Row ${row}: team name is missing before this row`);
      continue;
    }
    if (!fullName) {
      errors.push(`Row ${row}: missing full name`);
      continue;
    }
    if (!email || !/^[^\s@]+$/.test(email.split('@')[0] ?? '') || !email.endsWith(`@${domain}`)) {
      errors.push(
        `Row ${row}: missing or non-CarryBee email${email ? `: ${email}` : ''}`
      );
      continue;
    }

    const mapped = mapSheetRole(designation, roleValue);
    if ('error' in mapped) {
      errors.push(`Row ${row}: ${mapped.error}`);
      continue;
    }
    const role = mapped.role;

    if (epid && PLACEHOLDER_EPID_PATTERN.test(epid)) {
      warnings.push(
        `Row ${row}: EPID ${epid} looks like a placeholder (carried as-is)`
      );
    }

    const existing = drafts.get(email);
    if (!existing) {
      drafts.set(email, {
        fullName,
        email,
        epid,
        designation,
        role,
        teams:
          role === 'super_admin'
            ? []
            : [{ name: team, role: role as CarryBeeTeamRole }],
      });
      continue;
    }

    // Duplicate email: merge memberships, but conflicting identity data is
    // an error so nobody silently loses or changes a person's details.
    if (existing.fullName !== fullName) {
      errors.push(
        `Row ${row}: duplicate email ${email} with a different full name ("${existing.fullName}" vs "${fullName}")`
      );
    }
    if (existing.role !== role) {
      errors.push(
        `Row ${row}: duplicate email ${email} with conflicting roles (${existing.role} vs ${role})`
      );
    }
    if (epid && existing.epid && epid !== existing.epid) {
      errors.push(
        `Row ${row}: duplicate email ${email} with conflicting EPIDs (${existing.epid} vs ${epid})`
      );
    }
    if (!existing.epid && epid) existing.epid = epid;
    if (!existing.designation) existing.designation = designation;
    if (
      role !== 'super_admin' &&
      !existing.teams.some((entry) => entry.name === team)
    ) {
      existing.teams.push({ name: team, role: role as CarryBeeTeamRole });
    }
  }

  const users = [...drafts.values()];

  const superAdminCount = users.filter((user) => user.role === 'super_admin').length;
  if (superAdminCount !== 1) {
    errors.push(`Roster must contain exactly one super_admin; found ${superAdminCount}`);
  }

  const epidOwner = new Map<string, string>();
  for (const user of users) {
    if (!user.epid || PLACEHOLDER_EPID_PATTERN.test(user.epid)) continue;
    const existingEmail = epidOwner.get(user.epid);
    if (existingEmail && existingEmail !== user.email) {
      errors.push(`EPID ${user.epid} is assigned to multiple employees`);
    }
    epidOwner.set(user.epid, user.email);
  }

  const teams = new Map<string, boolean>();
  for (const user of users) {
    for (const team of user.teams) {
      teams.set(team.name, teams.get(team.name) || team.role === 'team_lead');
    }
  }
  const teamsWithoutLeads = [...teams.entries()]
    .filter(([, hasLead]) => !hasLead)
    .map(([name]) => name);
  if (teamsWithoutLeads.length) {
    errors.push(
      `Every team must have at least one team_lead; missing for: ${teamsWithoutLeads.join(', ')}`
    );
  }

  return { users, warnings, errors };
}
