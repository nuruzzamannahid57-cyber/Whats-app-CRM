import { describe, expect, it } from 'vitest';

import { normalizeTeamName, parseSheetRoster } from './roster';

// Synthetic fixtures only: fake names and @example-carrybee.test
// addresses — never the real roster. The parser's domain is passed via
// options so production stays hard-wired to @carrybee.com.
const DOMAIN = 'example-carrybee.test';

function sheet(...dataRows: string[]): string {
  // Mirrors the real export: two leading empty rows, a header row whose
  // cells G–H hold junk, then the data blocks.
  return [
    '',
    '',
    ',,,,,,Head of Business: Designation: Junk (header-row leftovers in G–H)',
    'Team Name,Full Name Name,Designation,Mail,EPID,Role',
    ...dataRows,
  ].join('\n');
}

function parse(...dataRows: string[]) {
  return parseSheetRoster(sheet(...dataRows), { emailDomain: DOMAIN });
}

describe('parseSheetRoster — structure', () => {
  it('parses a well-formed sheet: blank team carries down, emails lower-cased', () => {
    const result = parse(
      'Alpha Team,Alice Example,Team Lead,ALICE@Example-CarryBee.test,CL-90001,Activation Team Lead',
      ',Bob Example,Member,bob@example-carrybee.test,,Sales Member',
      'Head of Business,Heads Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toEqual([]);
    expect(result.users).toHaveLength(3);

    const alice = result.users.find((user) => user.email === `alice@${DOMAIN}`);
    expect(alice?.role).toBe('team_lead');
    expect(alice?.teams).toEqual([{ name: 'Alpha Team', role: 'team_lead' }]);

    // Blank team cell inherits the row above's team.
    const bob = result.users.find((user) => user.email === `bob@${DOMAIN}`);
    expect(bob?.teams).toEqual([{ name: 'Alpha Team', role: 'member' }]);
    expect(bob?.role).toBe('member');
  });

  it('maps roles: designation first, then Role text', () => {
    const result = parse(
      'Sales Team,Sales Lead Example,Team Lead,lead@example-carrybee.test,CL-90002,Activation Team Lead',
      'Sales Team,Second Lead Example,Team lead,second@example-carrybee.test,CL-90003,Corporate Sales Lead',
      'Sales Team,Plain Lead Example,Sales Manager,plain@example-carrybee.test,CL-90004,Sales Lead',
      'Sales Team,Member Example,Member,member@example-carrybee.test,,OSD Sales',
      'Sales Team,Viewer Example,Viewer,viewer@example-carrybee.test,,Viewer',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toEqual([]);
    const byEmail = new Map(result.users.map((user) => [user.email, user]));
    expect(byEmail.get(`lead@${DOMAIN}`)?.role).toBe('team_lead');
    expect(byEmail.get(`second@${DOMAIN}`)?.role).toBe('team_lead');
    // Designation not recognised → fall back to the Role text (ends in "Lead").
    expect(byEmail.get(`plain@${DOMAIN}`)?.role).toBe('team_lead');
    expect(byEmail.get(`member@${DOMAIN}`)?.role).toBe('member');
    expect(byEmail.get(`viewer@${DOMAIN}`)?.role).toBe('viewer');
    expect(byEmail.get(`head@${DOMAIN}`)?.role).toBe('super_admin');
  });

  it('maps "Head of Business" / "Super Admin" to super_admin and gives them no teams', () => {
    const result = parse(
      'Team One,Lead One,Team Lead,one@example-carrybee.test,CL-90010,Team One Team Lead',
      'Team One,Member One,Member,two@example-carrybee.test,,Team One Member',
      'Head of Business,Only Head,Super Admin,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toEqual([]);
    const head = result.users.find((user) => user.email === `head@${DOMAIN}`);
    expect(head?.role).toBe('super_admin');
    expect(head?.teams).toEqual([]);
  });

  it('applies the configured team alias (Key Account Management → KAM team)', () => {
    expect(normalizeTeamName('  Key Account   Management ')).toBe('KAM team');
    const result = parse(
      'Key Account Management,Kam Lead,Team Lead,kam@example-carrybee.test,CL-90011,KAM Team Lead',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toEqual([]);
    expect(result.users[0]?.teams[0]?.name).toBe('KAM team');
  });

  it('dedupes by lower-cased email and merges team memberships', () => {
    const result = parse(
      'IB Team,Multi Person,Team Lead,multi@example-carrybee.test,CL-90012,IB Team Lead',
      'Social,Multi Person,Team Lead,multi@example-carrybee.test,,Social Team Lead',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toEqual([]);
    // One person (two sheet rows) + the super admin.
    expect(result.users).toHaveLength(2);
    const multi = result.users.find((user) => user.email === `multi@${DOMAIN}`);
    expect(multi?.teams.map((team) => team.name)).toEqual(['IB Team', 'Social']);
    expect(multi?.teams.every((team) => team.role === 'team_lead')).toBe(true);
    expect(multi?.epid).toBe('CL-90012');
  });

  it('warns (not fails) on a placeholder EPID and keeps it as-is', () => {
    const result = parse(
      'Team A,Place Holder,Member,place@example-carrybee.test,CL-1234,Team A Member',
      'Team A,Team Lead,Team Lead,lead@example-carrybee.test,CL-90013,Team A Team Lead',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toEqual([]);
    expect(result.warnings.join(' ')).toContain('CL-1234');
    expect(result.warnings.join(' ')).toContain('placeholder');
    expect(
      result.users.find((user) => user.email === `place@${DOMAIN}`)?.epid
    ).toBe('CL-1234');
  });

  it('ignores junk rows and rows beyond column F', () => {
    const result = parse(
      'Team A,Team Lead Person,Team Lead,lead@example-carrybee.test,CL-90014,Team A Team Lead',
      ',,,,,,GARBAGE,JUNK',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toEqual([]);
    // The all-blank/junk row produced no phantom user.
    expect(result.users).toHaveLength(2);
  });
});

describe('parseSheetRoster — validation errors', () => {
  it('rejects non-CarryBee emails, listing the sheet row', () => {
    const result = parse(
      'Team A,Sneaky Person,Member,sneaky@gmail.com,,Team A Member',
      'Team A,Team Lead,Team Lead,lead@example-carrybee.test,CL-90015,Team A Team Lead',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toHaveLength(1);
    expect(result.errors[0]).toContain('Row 5');
    expect(result.errors[0]).toContain('sneaky@gmail.com');
  });

  it('rejects unknown designation + role with the row number (no silent default)', () => {
    const result = parse(
      'Team A,Mystery Person,Guru,mystery@example-carrybee.test,CL-90016,Wizard',
      'Team A,Team Lead,Team Lead,lead@example-carrybee.test,CL-90017,Team A Team Lead',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors).toHaveLength(1);
    expect(result.errors[0]).toContain('Row 5');
    expect(result.errors[0]).toContain('unknown role');
    expect(result.users.some((user) => user.email === `mystery@${DOMAIN}`)).toBe(false);
  });

  it('requires exactly one super_admin', () => {
    const noHead = parse(
      'Team A,Team Lead,Team Lead,lead@example-carrybee.test,CL-90018,Team A Team Lead',
    );
    expect(noHead.errors.join(' ')).toContain('exactly one super_admin; found 0');

    const twoHeads = parse(
      'Team A,Team Lead,Team Lead,lead@example-carrybee.test,CL-90019,Team A Team Lead',
      'Head of Business,Head One,Head of Business,head1@example-carrybee.test,,Super Admin',
      'Head of Business,Head Two,Head of Business,head2@example-carrybee.test,,Super Admin',
    );
    expect(twoHeads.errors.join(' ')).toContain('exactly one super_admin; found 2');
  });

  it('requires every team to have at least one team_lead', () => {
    const result = parse(
      'Leadless Team,Plain Member,Member,member@example-carrybee.test,,Leadless Member',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors.join(' ')).toContain(
      'Every team must have at least one team_lead; missing for: Leadless Team'
    );
  });

  it('rejects conflicting duplicate identities', () => {
    const conflict = parse(
      'Team A,First Name,Team Lead,dup@example-carrybee.test,CL-90020,Team A Team Lead',
      'Team A,Second Name,Team Lead,dup@example-carrybee.test,,Team A Team Lead',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );
    expect(conflict.errors.join(' ')).toContain('different full name');

    const roleConflict = parse(
      'Team A,Dup Person,Team Lead,dup@example-carrybee.test,CL-90021,Team A Team Lead',
      'Team A,Dup Person,Member,dup@example-carrybee.test,,Team A Member',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );
    expect(roleConflict.errors.join(' ')).toContain('conflicting roles');
  });

  it('rejects duplicate real EPIDs across different people', () => {
    const result = parse(
      'Team A,Person One,Team Lead,one@example-carrybee.test,CL-90022,Team A Team Lead',
      'Team A,Person Two,Member,two@example-carrybee.test,CL-90022,Team A Member',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors.join(' ')).toContain('CL-90022 is assigned to multiple employees');
  });

  it('requires a team name before the first data row', () => {
    const result = parse(
      ',Orphan Person,Member,orphan@example-carrybee.test,,Orphan Member',
      'Head of Business,Head Example,Head of Business,head@example-carrybee.test,,Super Admin',
    );

    expect(result.errors.join(' ')).toContain('team name is missing before this row');
  });
});
