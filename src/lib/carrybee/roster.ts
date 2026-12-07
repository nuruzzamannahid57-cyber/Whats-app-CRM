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
