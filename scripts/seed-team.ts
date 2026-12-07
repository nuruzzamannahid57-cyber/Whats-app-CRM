import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createClient } from '@supabase/supabase-js';
import { parseTeamRoster } from '../src/lib/carrybee/roster.ts';
import {
  getProfileGatePatch,
  getProfileReactivationPatch,
} from '../src/lib/carrybee/seed-policy.ts';
import {
  buildRosterSyncPlan,
  type ExistingAuthUser,
  type ExistingMembership,
  type ExistingProfile,
  type ExistingProvision,
  type ExistingTeam,
} from '../src/lib/carrybee/seed-plan.ts';

export interface SeederOptions {
  args?: string[];
  env?: NodeJS.ProcessEnv;
  clientFactory?: typeof createClient;
  logger?: Pick<Console, 'info'>;
  loadEnvironment?: boolean;
}

export async function runSeeder(options: SeederOptions = {}) {
  if (options.loadEnvironment !== false) {
    try {
      process.loadEnvFile('.env.local');
    } catch {
      // Environment may already be injected by the deployment shell.
    }
  }

  const args = options.args ?? process.argv.slice(2);
  const env = options.env ?? process.env;
  const clientFactory = options.clientFactory ?? createClient;
  const logger = options.logger ?? console;
  const csvPathArg = args.find((arg) => !arg.startsWith('--'));
  const resetFlagArg = args.find((arg) =>
    arg.startsWith('--reset-password-flag=')
  );
  const reactivateArgs = args.filter((arg) => arg.startsWith('--reactivate='));
  const expectUsersArg = args.find((arg) => arg.startsWith('--expect-users='));
  const prune = args.includes('--prune');
  const deactivateMissing = args.includes('--deactivate-missing');
  const lockdownUnprovisioned = args.includes('--lockdown-unprovisioned');
  const dryRun = args.includes('--dry-run');
  const yes = args.includes('--yes');
  const knownArgs = new Set([
    csvPathArg,
    resetFlagArg,
    ...reactivateArgs,
    expectUsersArg,
    ...(prune ? ['--prune'] : []),
    ...(deactivateMissing ? ['--deactivate-missing'] : []),
    ...(lockdownUnprovisioned ? ['--lockdown-unprovisioned'] : []),
    ...(dryRun ? ['--dry-run'] : []),
    ...(yes ? ['--yes'] : []),
  ]);
  const unknownArgs = args.filter((arg) => !knownArgs.has(arg));
  if (unknownArgs.length) {
    throw new Error(`Unknown seeder argument(s): ${unknownArgs.join(', ')}`);
  }

  const resetPasswordEmail = resetFlagArg
    ? resetFlagArg.slice('--reset-password-flag='.length).trim().toLowerCase()
    : null;
  const reactivateEmails = [
    ...new Set(
      reactivateArgs
        .map((arg) => arg.slice('--reactivate='.length).trim().toLowerCase())
        .filter(Boolean)
    ),
  ];
  if (reactivateArgs.some((arg) => !arg.slice('--reactivate='.length).trim())) {
    throw new Error('--reactivate requires an email address.');
  }
  const expectedUsersText = expectUsersArg?.slice('--expect-users='.length);
  if (
    expectedUsersText !== undefined &&
    !/^\d+$/.test(expectedUsersText)
  ) {
    throw new Error('--expect-users must be a non-negative integer.');
  }
  const expectedUsers =
    expectedUsersText === undefined ? null : Number(expectedUsersText);
  if (expectedUsers !== null && !Number.isSafeInteger(expectedUsers)) {
    throw new Error('--expect-users must be a non-negative integer.');
  }

  const csvPath = resolve(csvPathArg ?? 'data/team-roster.local.csv');
  const users = parseTeamRoster(readFileSync(csvPath, 'utf8'));
  if (expectedUsers !== null && users.length !== expectedUsers) {
    throw new Error(
      `Expected ${expectedUsers} unique employees after email deduplication; parsed ${users.length}.`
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
  for (const email of reactivateEmails) {
    if (!users.some((user) => user.email === email)) {
      throw new Error(`--reactivate email is not present in the roster: ${email}`);
    }
  }

  const supabaseUrl = env.NEXT_PUBLIC_SUPABASE_URL;
  const serviceKey = env.SUPABASE_SERVICE_ROLE_KEY;
  if (!supabaseUrl || !serviceKey) {
    throw new Error(
      'Set NEXT_PUBLIC_SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY before seeding.'
    );
  }
  const client = clientFactory(supabaseUrl, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });

  const authUsers: ExistingAuthUser[] = [];
  for (let page = 1; ; page += 1) {
    const { data, error } = await client.auth.admin.listUsers({
      page,
      perPage: 1000,
    });
    if (error) throw error;
    authUsers.push(...data.users.map(({ id, email }) => ({ id, email })));
    if (data.users.length < 1000) break;
  }

  const [profilesResult, provisionsResult, teamsResult, membershipsResult] =
    await Promise.all([
      client
        .from('profiles')
        .select('user_id, email, account_id, is_active, force_password_change'),
      client.from('carrybee_user_provisions').select('email'),
      client.from('teams').select('id, name, slug'),
      client.from('team_members').select('team_id, user_id, role_in_team'),
    ]);
  if (profilesResult.error) throw profilesResult.error;
  if (provisionsResult.error) throw provisionsResult.error;
  if (teamsResult.error) throw teamsResult.error;
  if (membershipsResult.error) throw membershipsResult.error;

  const plan = buildRosterSyncPlan({
    users,
    authUsers,
    profiles: (profilesResult.data ?? []) as ExistingProfile[],
    provisions: (provisionsResult.data ?? []) as ExistingProvision[],
    teams: (teamsResult.data ?? []) as ExistingTeam[],
    memberships: (membershipsResult.data ?? []) as ExistingMembership[],
  });
  const invalidReactivations = reactivateEmails.filter(
    (email) => !plan.inactiveRosterUsers.includes(email)
  );
  if (invalidReactivations.length) {
    throw new Error(
      `--reactivate requires an existing inactive roster profile: ${invalidReactivations.join(', ')}`
    );
  }
  const reactivationCandidates = plan.inactiveRosterUsers.filter((email) =>
    reactivateEmails.includes(email)
  );
  const inactiveNotReactivated = plan.inactiveRosterUsers.filter(
    (email) => !reactivateEmails.includes(email)
  );
  const plannedDeactivations = [
    ...new Set([
      ...(deactivateMissing ? plan.deactivateMissing : []),
      ...(lockdownUnprovisioned ? plan.lockdownUnprovisioned : []),
    ]),
  ].sort();
  const destructive = prune || deactivateMissing || lockdownUnprovisioned;
  const planReport = {
    dryRun: dryRun || (destructive && !yes),
    created: plan.invited,
    updated: plan.updated,
    invited: plan.invited,
    deactivated: plannedDeactivations,
    inactiveNotReactivated,
    reactivating: reactivationCandidates,
    deactivationCandidates: plan.deactivateMissing,
    lockdownCandidates: plan.lockdownUnprovisioned,
    provisionsToRemove: deactivateMissing ? plan.removeProvisionEmails : [],
    pruned: prune ? plan.pruneMemberships : [],
    pruneCandidates: plan.pruneMemberships,
    teamsToCreate: plan.newTeams,
    membershipWrites: users.reduce((count, user) => count + user.teams.length, 0),
    resetPasswordFlag: resetPasswordEmail,
  };
  logger.info('CarryBee roster plan:');
  logger.info(JSON.stringify(planReport, null, 2));

  if (dryRun) {
    logger.info('Dry run complete; no database writes were made.');
    return;
  }
  if (destructive && !yes) {
    logger.info(
      'No writes made for destructive options. Review the plan above, then rerun with --yes to confirm.'
    );
    return;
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

  const teamUpsert = await client
    .from('teams')
    .upsert(plan.teamRows, { onConflict: 'slug' });
  if (teamUpsert.error) throw teamUpsert.error;
  const { data: teams, error: teamReadError } = await client
    .from('teams')
    .select('id, name, slug')
    .in(
      'slug',
      plan.teamRows.map((team) => team.slug)
    );
  if (teamReadError) throw teamReadError;
  const teamByName = new Map((teams ?? []).map((team) => [team.name, team.id]));

  const userIds = new Map<string, string>();
  const newlyInvitedEmails = new Set<string>();
  let invitedCount = 0;
  for (const user of users) {
    let authUser = plan.authByEmail.get(user.email);
    if (!authUser) {
      const { data, error } = await client.auth.admin.inviteUserByEmail(
        user.email,
        { data: { full_name: user.fullName } }
      );
      if (error)
        throw new Error(`Could not invite ${user.email}: ${error.message}`);
      if (!data.user)
        throw new Error(
          `Supabase did not return an Auth user for ${user.email}.`
        );
      authUser = { id: data.user.id, email: data.user.email ?? user.email };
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

  if (reactivationCandidates.length) {
    const profilesByEmail = new Map(
      ((profilesResult.data ?? []) as ExistingProfile[]).map((profile) => [
        profile.email?.trim().toLowerCase() ?? '',
        profile,
      ])
    );
    const idsToReactivate = reactivationCandidates
      .map((email) => profilesByEmail.get(email)?.user_id)
      .filter((id): id is string => Boolean(id));
    if (idsToReactivate.length) {
      const { error } = await client
        .from('profiles')
        .update(getProfileReactivationPatch(true))
        .in('user_id', idsToReactivate);
      if (error) throw error;
    }
  }

  if (deactivateMissing || lockdownUnprovisioned) {
    const profilesByEmail = new Map(
      ((profilesResult.data ?? []) as ExistingProfile[]).map((profile) => [
        profile.email?.trim().toLowerCase() ?? '',
        profile,
      ])
    );
    const emailsToDeactivate = new Set(
      deactivateMissing
        ? plan.deactivateMissing
        : plan.lockdownUnprovisioned
    );
    const idsToDeactivate = [...emailsToDeactivate]
      .map((email) => profilesByEmail.get(email)?.user_id)
      .filter((id): id is string => Boolean(id));
    if (idsToDeactivate.length) {
      const { error } = await client
        .from('profiles')
        .update({ is_active: false })
        .in('user_id', idsToDeactivate);
      if (error) throw error;
    }
    if (deactivateMissing && plan.removeProvisionEmails.length) {
      const { error } = await client
        .from('carrybee_user_provisions')
        .delete()
        .in('email', plan.removeProvisionEmails);
      if (error) throw error;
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
  const membershipSync = await client.rpc('carrybee_sync_memberships', {
    p_memberships: memberships,
    p_prune: prune,
  });
  if (membershipSync.error) throw membershipSync.error;

  logger.info(
    `CarryBee roster synchronized: ${users.length} users, ${plan.teamRows.length} teams, ${memberships.length} team memberships; ${invitedCount} invitations sent; prune ${prune ? 'enabled' : 'disabled'}.`
  );
  logger.info(
    'Newly invited accounts are marked for a forced password change; existing account flags were preserved.'
  );
  if (resetPasswordEmail) {
    logger.info(`Forced password change enabled for ${resetPasswordEmail}.`);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  runSeeder().catch((error: unknown) => {
    console.error(error instanceof Error ? error.message : error);
    process.exitCode = 1;
  });
}
