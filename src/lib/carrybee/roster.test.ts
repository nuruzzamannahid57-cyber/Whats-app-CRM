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
      'team,full_name,email,epid,designation,role\nCorporate,Test User, TEST@CARRYBEE.COM ,,Seller,member';
    expect(parseTeamRoster(csv)[0]?.email).toBe('test@carrybee.com');
    expect(() =>
      parseTeamRoster(csv.replace('TEST@CARRYBEE.COM', 'test@example.com'))
    ).toThrow('non-CarryBee email');
  });
});
