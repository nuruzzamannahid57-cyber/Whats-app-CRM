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

/** Parse CSV while honoring quoted fields and escaped quotes. */
export function parseCsv(source: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;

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
      row.push(cell);
      cell = '';
    } else if (character === '\n' || character === '\r') {
      if (character === '\r' && source[index + 1] === '\n') index += 1;
      row.push(cell);
      if (row.some((value) => value.trim() !== '')) rows.push(row);
      row = [];
      cell = '';
    } else {
      cell += character;
    }
  }

  if (quoted) throw new Error('Roster CSV has an unterminated quoted value');
  row.push(cell);
  if (row.some((value) => value.trim() !== '')) rows.push(row);
  return rows;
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
    const team = teamValue.trim();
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
    if (role === 'super_admin' && team !== 'Head of Business') {
      throw new Error(
        `Only Head of Business can be a super admin (row ${rowIndex + 2})`
      );
    }
    if (role !== 'super_admin' && team === 'Head of Business') {
      throw new Error(
        `Head of Business is a role-only roster row (row ${rowIndex + 2})`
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
      if (!existing.teams.some((entry) => entry.name === team)) {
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

  return [...users.values()];
}
