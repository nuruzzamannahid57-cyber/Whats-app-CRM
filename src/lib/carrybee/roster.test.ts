import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { parseCsv, parseTeamRoster } from './roster';

const rosterCsv = readFileSync(
  resolve(process.cwd(), 'data/team-roster.csv'),
  'utf8'
);

describe('CarryBee roster parser', () => {
  it('deduplicates repeated emails while retaining multiple team memberships', () => {
    const users = parseTeamRoster(rosterCsv);
    expect(parseCsv(rosterCsv)).toHaveLength(41);
    expect(users).toHaveLength(39);
    expect(
      users.filter((user) => user.email === 'sufian.ahmed@carrybee.com')
    ).toHaveLength(1);
    expect(
      users.find((user) => user.email === 'sufian.ahmed@carrybee.com')?.teams
    ).toEqual([
      { name: 'IB', role: 'team_lead' },
      { name: 'Social', role: 'team_lead' },
    ]);
  });

  it('keeps missing EPIDs null and preserves quoted CSV commas', () => {
    const users = parseTeamRoster(rosterCsv);
    expect(
      users.find((user) => user.email === 'md.istiaque@carrybee.com')?.epid
    ).toBeNull();
    expect(
      users.find((user) => user.email === 'sufian.ahmed@carrybee.com')?.epid
    ).toBe('CL-1234');
  });

  it('does not merge two similarly named employees', () => {
    const mahmuduls = parseTeamRoster(rosterCsv).filter((user) =>
      user.fullName.includes('Mahmudul Hasan')
    );
    expect(mahmuduls).toHaveLength(2);
    expect(
      mahmuduls.map((user) => [user.email, user.epid, user.teams[0]?.name])
    ).toEqual([
      ['mahmudul.hasan@carrybee.com', 'CL-86240', 'Activation'],
      ['mahmud.hasan@carrybee.com', 'CL-84258', 'IB'],
    ]);
  });

  it('normalizes emails and rejects non-CarryBee roster entries', () => {
    const csv =
      'team,full_name,email,epid,designation,role\nNew Unit,Team Lead, LEAD@CARRYBEE.COM ,,Seller,team_lead\nOperations,Admin,ADMIN@CARRYBEE.COM,,Admin,super_admin';
    expect(parseTeamRoster(csv)[0]?.email).toBe('lead@carrybee.com');
    expect(() =>
      parseTeamRoster(csv.replace('LEAD@CARRYBEE.COM', 'lead@example.com'))
    ).toThrow('non-CarryBee email');
  });

  it('accepts new teams and names without a hard-coded roster size or admin identity', () => {
    const csv = [
      'team,full_name,email,epid,designation,role',
      'Customer Success,Lead One,lead.one@carrybee.com,CB-1,Lead,team_lead',
      'Warehouse Ops,Lead Two,lead.two@carrybee.com,CB-2,Lead,team_lead',
      'Executive,Admin One,admin.one@carrybee.com,CB-3,Admin,super_admin',
      'Customer Success,Member One,member.one@carrybee.com,,Agent,member',
    ].join('\n');
    expect(parseTeamRoster(csv).map((user) => user.email)).toHaveLength(4);
  });

  it('requires one super admin, a lead for every team, and unique EPIDs', () => {
    const header = 'team,full_name,email,epid,designation,role';
    const rows = [
      'Sales,Lead,sales@carrybee.com,CB-1,Lead,team_lead',
      'Executive,Admin,admin@carrybee.com,CB-2,Admin,super_admin',
    ];
    expect(parseTeamRoster([header, ...rows].join('\n'))).toHaveLength(2);
    expect(() =>
      parseTeamRoster([header, rows[0], rows[1], 'Support,Agent,agent@carrybee.com,CB-3,Agent,member'].join('\n'))
    ).toThrow('at least one team_lead');
    expect(() =>
      parseTeamRoster([header, rows[0], rows[1], 'Other Admin,Admin,other@carrybee.com,CB-4,Admin,super_admin'].join('\n'))
    ).toThrow('exactly one super_admin');
    expect(() =>
      parseTeamRoster([header, rows[0], 'Support Lead,Support,lead@carrybee.com,CB-1,Lead,team_lead', rows[1]].join('\n'))
    ).toThrow('EPID CB-1 is assigned to multiple employees');
  });
});
