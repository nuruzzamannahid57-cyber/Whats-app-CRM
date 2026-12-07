import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { createClient } from '@supabase/supabase-js';
import { parseTeamRoster } from '../src/lib/carrybee/roster.ts';
import { getProfileGatePatch } from '../src/lib/carrybee/seed-policy.ts';

const TEAM_NAMES: Record<string, string> = {
  corporate: 'Corporate',
  kam: 'KAM',
  cm: 'CM',
  'osd-business': 'OSD Business',
  'isd-business': 'ISD Business',
  'sub-business': 'SUB Business',
  activation: 'Activation',
  ib: 'IB',
  social: 'Social',
};

function slugify(value: string): string {
  return value
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

async function main() {
  try {
    process.loadEnvFile('.env.local');
  } catch {
    // Environment may already be injected by the deployment shell.
  }

  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!supabaseUrl || !serviceKey) {
    throw new Error(
      'Set NEXT_PUBLIC_SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY before seeding.'
    );
  }

  const client = createClient(supabaseUrl, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const args = process.argv.slice(2);
  const csvPathArg = args.find((arg) => !arg.startsWith('--'));
  const resetFlagArg = args.find((arg) =>
    arg.startsWith('--reset-password-flag=')
  );
  const unknownArgs = args.filter(
    (arg) => arg !== csvPathArg && arg !== resetFlagArg
  );
  if (unknownArgs.length) {
    throw new Error(`Unknown seeder argument(s): ${unknownArgs.join(', ')}`);
  }
  const resetPasswordEmail = resetFlagArg
    ? resetFlagArg.slice('--reset-password-flag='.length).trim().toLowerCase()
    : null;
  const csvPath = resolve(csvPathArg ?? 'data/team-roster.csv');
  const users = parseTeamRoster(readFileSync(csvPath, 'utf8'));
  if (users.length !== 39) {
    throw new Error(
      `Expected 39 unique employees after email deduplication; parsed ${users.length}.`
    );
  }
  const superAdmin = users.find((user) => user.role === 'super_admin');
  if (!superAdmin || superAdmin.email !== 'golam.muktadir@carrybee.com') {
    throw new Error(
      'The roster must contain Md. Golam Muktadir as the single super admin.'
    );
  }
  if (
    resetPasswordEmail &&
    !users.some((user) => user.email === resetPasswordEmail)
  ) {
    throw new Error(
      `--reset-password-flag email is not present in the roster: ${resetPasswordEmail}`
    );
  }

  const provisions = users.map(
    ({ email, fullName, epid, designation, role }) => ({
      email,
      full_name: fullName,
      epid,
      designation,
      carrybee_role: role,
    })
  );
  const provisionResult = await client
    .from('carrybee_user_provisions')
    .upsert(provisions, { onConflict: 'email' });
  if (provisionResult.error) throw provisionResult.error;

  const teamNames = [
    ...new Set(users.flatMap((user) => user.teams.map((team) => team.name))),
  ];
  const teamRows = teamNames.map((name) => ({ name, slug: slugify(name) }));
  const invalidTeams = teamRows.filter(
    (team) => TEAM_NAMES[team.slug] !== team.name
  );
  if (invalidTeams.length) {
    throw new Error(
      `Unexpected team(s) in roster: ${invalidTeams.map((team) => team.name).join(', ')}`
    );
  }
  const teamUpsert = await client
    .from('teams')
    .upsert(teamRows, { onConflict: 'slug' });
  if (teamUpsert.error) throw teamUpsert.error;
  const { data: teams, error: teamReadError } = await client
    .from('teams')
    .select('id, name, slug')
    .in(
      'slug',
      teamRows.map((team) => team.slug)
    );
  if (teamReadError) throw teamReadError;
  const teamByName = new Map((teams ?? []).map((team) => [team.name, team.id]));

  const existingByEmail = new Map<string, { id: string }>();
  for (let page = 1; ; page += 1) {
    const { data, error } = await client.auth.admin.listUsers({
      page,
      perPage: 1000,
    });
    if (error) throw error;
    for (const user of data.users) {
      if (user.email)
        existingByEmail.set(user.email.trim().toLowerCase(), { id: user.id });
    }
    if (data.users.length < 1000) break;
  }

  const userIds = new Map<string, string>();
  const newlyInvitedEmails = new Set<string>();
  let invitedCount = 0;
  for (const user of users) {
    let authUser = existingByEmail.get(user.email);
    if (!authUser) {
      const { data, error } = await client.auth.admin.inviteUserByEmail(
        user.email,
        {
          data: { full_name: user.fullName },
        }
      );
      if (error)
        throw new Error(`Could not invite ${user.email}: ${error.message}`);
      if (!data.user)
        throw new Error(
          `Supabase did not return an Auth user for ${user.email}.`
        );
      authUser = { id: data.user.id };
      existingByEmail.set(user.email, authUser);
      newlyInvitedEmails.add(user.email);
      invitedCount += 1;
    }
    userIds.set(user.email, authUser.id);
  }

  const accountRole = (role: string) =>
    role === 'super_admin'
      ? 'owner'
      : role === 'team_lead'
        ? 'admin'
        : role === 'viewer'
          ? 'viewer'
          : 'agent';
  for (const user of users) {
    const userId = userIds.get(user.email);
    if (!userId) throw new Error(`Could not resolve ${user.email}.`);
    const { data: profile, error: profileReadError } = await client
      .from('profiles')
      .select('account_id')
      .eq('user_id', userId)
      .maybeSingle();
    if (profileReadError) throw profileReadError;
    if (!profile?.account_id) {
      throw new Error(`Auth profile/account bootstrap is missing for ${user.email}.`);
    }

    // Keep the upstream per-account data boundary until Phase 2's team
    // owner/team RLS is installed. Repointing every profile into one
    // company account now would expose legacy account data to all users.
    const { error: accountError } = await client
      .from('accounts')
      .update({
        ...(user.role === 'super_admin' ? { name: 'CarryBee Express Ltd.' } : {}),
        default_currency: 'BDT',
        default_timezone: 'Asia/Dhaka',
      })
      .eq('id', profile.account_id);
    if (accountError) throw accountError;

    const { error } = await client
      .from('profiles')
      .update({
        full_name: user.fullName,
        email: user.email,
        account_role: accountRole(user.role),
        epid: user.epid,
        designation: user.designation,
        carrybee_role: user.role,
        ...getProfileGatePatch({
          newlyInvited: newlyInvitedEmails.has(user.email),
          resetPasswordFlag: resetPasswordEmail === user.email,
        }),
        preferred_locale: 'en',
      })
      .eq('user_id', userId);
    if (error) {
      throw new Error(`Could not provision profile ${user.email}: ${error.message}`);
    }
  }

  const memberships = users.flatMap((user) =>
    user.teams.map(({ name, role }) => {
      const teamId = teamByName.get(name);
      if (!teamId) throw new Error(`Team row missing: ${name}`);
      return {
        team_id: teamId,
        user_id: userIds.get(user.email)!,
        role_in_team: role,
      };
    })
  );
  const memberIds = [
    ...new Set(memberships.map((membership) => membership.user_id)),
  ];
  if (memberIds.length) {
    const { error } = await client
      .from('team_members')
      .delete()
      .in('user_id', memberIds);
    if (error) throw error;
  }
  const membershipUpsert = await client
    .from('team_members')
    .upsert(memberships, { onConflict: 'team_id,user_id' });
  if (membershipUpsert.error) throw membershipUpsert.error;

  console.info(
    `CarryBee roster synchronized: ${users.length} users, ${teamNames.length} teams, ${memberships.length} team memberships; ${invitedCount} invitations sent.`
  );
  console.info(
    'Newly invited accounts are marked for a forced password change; existing account flags were preserved.'
  );
  if (resetPasswordEmail) {
    console.info(`Forced password change enabled for ${resetPasswordEmail}.`);
  }
}

main().catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
});
