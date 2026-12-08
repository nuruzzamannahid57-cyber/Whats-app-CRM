-- Behavioral regression tests for CarryBee controls. This file runs after a
-- clean local reset and rolls back every fixture on success.
BEGIN;

-- This suite targets RLS and trigger behavior, not the separate table-ACL
-- contract. Grant the minimum legacy profile/account privileges needed by the
-- authenticated probes; the transaction rollback restores the original ACLs.
GRANT SELECT ON public.accounts TO authenticated;
GRANT SELECT ON public.profiles TO authenticated;

-- Fixed identifiers let each role switch install a matching JWT subject.
-- All rows are rolled back at the end of the file.
-- Auth normally writes through its privileged GoTrue role. Exercise its
-- auth.users triggers as the privileged test connection, without attempting
-- to alter ownership or RLS on Supabase-managed auth.users. Explicit JWT claims
-- below still let auth.uid()-based helpers observe the synthetic test user.

INSERT INTO public.carrybee_user_provisions
  (email, full_name, designation, carrybee_role)
VALUES
  ('behavior-member@carrybee.com', 'Behavior Member', 'Tester', 'member'),
  ('behavior-super@carrybee.com', 'Behavior Super Admin', 'Tester', 'super_admin'),
  ('behavior-lead@carrybee.com', 'Behavior Team Lead', 'Tester', 'team_lead'),
  ('behavior-member-b@carrybee.com', 'Behavior Member B', 'Tester', 'member'),
  ('behavior-member-c@carrybee.com', 'Behavior Member C', 'Tester', 'member'),
  ('behavior-inactive@carrybee.com', 'Behavior Inactive Member', 'Tester', 'member'),
  ('behavior-gated@carrybee.com', 'Behavior Gated Member', 'Tester', 'member'),
  ('behavior-viewer@carrybee.com', 'Behavior Viewer', 'Tester', 'viewer'),
  ('behavior-team-c@carrybee.com', 'Behavior Team C Member', 'Tester', 'member'),
  ('behavior-no-team@carrybee.com', 'Behavior No-Team User', 'Tester', 'member');

-- Supporting team identities are provisioned by the trusted database role.
INSERT INTO auth.users
  (id, instance_id, aud, role, email, encrypted_password,
   email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
   created_at, updated_at)
VALUES
  ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-super@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('10000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-lead@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('10000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-member-b@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('10000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-member-c@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('10000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-inactive@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('10000000-0000-0000-0000-000000000007', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-gated@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('10000000-0000-0000-0000-000000000008', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-viewer@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('10000000-0000-0000-0000-000000000009', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-team-c@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('10000000-0000-0000-0000-000000000010', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'behavior-no-team@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now());

INSERT INTO public.teams (id, name, slug)
VALUES
  ('20000000-0000-0000-0000-000000000001', 'Behavior Team A', 'behavior-team-a'),
  ('20000000-0000-0000-0000-000000000002', 'Behavior Team B', 'behavior-team-b'),
  ('20000000-0000-0000-0000-000000000003', 'Behavior Team C', 'behavior-team-c');

UPDATE public.profiles
SET is_active = TRUE, force_password_change = FALSE
WHERE user_id IN (
  '10000000-0000-0000-0000-000000000002',
  '10000000-0000-0000-0000-000000000003',
  '10000000-0000-0000-0000-000000000004',
  '10000000-0000-0000-0000-000000000005',
  '10000000-0000-0000-0000-000000000006',
  '10000000-0000-0000-0000-000000000007',
  '10000000-0000-0000-0000-000000000008',
  '10000000-0000-0000-0000-000000000009',
  '10000000-0000-0000-0000-000000000010'
);
UPDATE public.profiles SET is_active = FALSE
WHERE user_id = '10000000-0000-0000-0000-000000000006';
UPDATE public.profiles SET force_password_change = TRUE
WHERE user_id = '10000000-0000-0000-0000-000000000007';

INSERT INTO public.team_members (team_id, user_id, role_in_team)
VALUES
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003', 'team_lead'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000003', 'team_lead'),
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000005', 'member'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000005', 'member'),
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000006', 'member'),
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000007', 'member'),
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000008', 'viewer'),
  ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000009', 'member');

-- Signup rejection and successful provisioned signup execute through the
-- privileged test connection, matching the GoTrue service's database access.
DO $$
BEGIN
  BEGIN
    INSERT INTO auth.users
      (id, instance_id, aud, role, email, encrypted_password,
       email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
    VALUES
      ('10000000-0000-0000-0000-000000000011', '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'outside@example.net', '', now(), '{}', '{}', now(), now());
    RAISE EXCEPTION 'non-CarryBee signup unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  BEGIN
    INSERT INTO auth.users
      (id, instance_id, aud, role, email, encrypted_password,
       email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
    VALUES
      ('10000000-0000-0000-0000-000000000012', '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'not-provisioned@carrybee.com', '', now(), '{}', '{}', now(), now());
    RAISE EXCEPTION 'unprovisioned CarryBee signup unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  INSERT INTO auth.users
    (id, instance_id, aud, role, email, encrypted_password,
     email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  VALUES
    ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000',
     'authenticated', 'authenticated', 'behavior-member@carrybee.com', '', now(),
     '{"provider":"email","providers":["email"]}', '{}', now(), now());

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = '10000000-0000-0000-0000-000000000001'
      AND force_password_change
      AND is_active
  ) THEN
    RAISE EXCEPTION 'provisioned signup did not create an active forced-password profile';
  END IF;
END;
$$;

-- Membership exists before the first-login checks: password-gated users must
-- be denied even when their roster row and JWT are otherwise valid.
INSERT INTO public.team_members (team_id, user_id, role_in_team)
VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'member');

-- Capture the synthetic profile's account ID using the trusted test connection;
-- the authenticated checks below need not grant direct profile-table reads.
SELECT set_config(
  'phase2.test_account_id',
  (SELECT account_id::text FROM public.profiles
   WHERE user_id = '10000000-0000-0000-0000-000000000001'),
  TRUE
);

-- Evaluate table and helper access as the signed-in first-login user. The
-- auth.users writes remain privileged just like real GoTrue operations.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000001', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF public.is_active_user() THEN
    RAISE EXCEPTION 'first-login user passed the active/password gate';
  END IF;
  IF public.can_read_team('20000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'password-gated user passed team authorization despite a roster row';
  END IF;
  IF (SELECT count(*) FROM public.teams) <> 0 THEN
    RAISE EXCEPTION 'password-gated user read team metadata';
  END IF;
  IF (SELECT count(*) FROM public.team_members) <> 0 THEN
    RAISE EXCEPTION 'password-gated user read team-member rows';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.accounts
    WHERE id = current_setting('phase2.test_account_id')::UUID
  ) THEN
    RAISE EXCEPTION 'first-login user read account data before password change';
  END IF;
END;
$$;
RESET ROLE;

-- This changes the Auth password hash through the privileged test connection;
-- the Auth trigger, not a direct profile write, must clear the password gate.
UPDATE auth.users
SET encrypted_password = '$2a$10$92IXUNpkjO0rOQ5byMi.Ye4oKoEa3Ro9llC/.og/at2uheWG/igi.'
WHERE id = '10000000-0000-0000-0000-000000000001';
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = '10000000-0000-0000-0000-000000000001'
      AND force_password_change
  ) THEN
    RAISE EXCEPTION 'Auth password change did not clear first-login gate';
  END IF;
END;
$$;

-- The real password change restores access only through the current profile.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000001', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF NOT public.is_active_user()
     OR NOT public.can_read_team('20000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'password-changed user did not regain current team access';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.accounts
    WHERE id = current_setting('phase2.test_account_id')::UUID
  ) THEN
    RAISE EXCEPTION 'password-changed user still cannot read account data';
  END IF;
END;
$$;
RESET ROLE;

-- A user can edit ordinary profile data but every listed privilege field is
-- rejected by the authenticated-role trigger. Each statement is isolated so
-- one expected exception does not hide a later assertion.
SET LOCAL ROLE authenticated;
DO $$
DECLARE
  v_statement TEXT;
BEGIN
  FOREACH v_statement IN ARRAY ARRAY[
    $sql$UPDATE public.profiles SET carrybee_role = 'super_admin' WHERE user_id = '10000000-0000-0000-0000-000000000001'$sql$,
    $sql$UPDATE public.profiles SET account_role = 'owner' WHERE user_id = '10000000-0000-0000-0000-000000000001'$sql$,
    $sql$UPDATE public.profiles SET account_id = gen_random_uuid() WHERE user_id = '10000000-0000-0000-0000-000000000001'$sql$,
    $sql$UPDATE public.profiles SET is_active = FALSE WHERE user_id = '10000000-0000-0000-0000-000000000001'$sql$,
    $sql$UPDATE public.profiles SET force_password_change = TRUE WHERE user_id = '10000000-0000-0000-0000-000000000001'$sql$,
    $sql$UPDATE public.profiles SET epid = 'UNAUTHORIZED-EPID' WHERE user_id = '10000000-0000-0000-0000-000000000001'$sql$,
    $sql$UPDATE public.profiles SET email = 'changed@carrybee.com' WHERE user_id = '10000000-0000-0000-0000-000000000001'$sql$
  ] LOOP
    BEGIN
      EXECUTE v_statement;
      RAISE EXCEPTION 'privileged profile update unexpectedly succeeded: %', v_statement;
    EXCEPTION WHEN insufficient_privilege THEN
      NULL;
    END;
  END LOOP;

  UPDATE public.profiles
  SET full_name = 'Updated Behavior Member', preferred_locale = 'es'
  WHERE user_id = '10000000-0000-0000-0000-000000000001';
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = '10000000-0000-0000-0000-000000000001'
      AND full_name = 'Updated Behavior Member' AND preferred_locale = 'es'
  ) THEN
    RAISE EXCEPTION 'allowed self-service profile fields were not updated';
  END IF;
END;
$$;
RESET ROLE;

-- Existing role mapping and the legacy account-move guard are tested by
-- attempting a member move as a non-super-admin and accepting a super-admin
-- move. Membership sync is service-role-only and is tested as the DB owner.
DO $$
DECLARE
  v_member_account UUID;
  v_super_account UUID;
  v_role public.account_role_enum;
  v_blocked BOOLEAN := FALSE;
BEGIN
  SELECT account_id INTO STRICT v_member_account
  FROM public.profiles WHERE user_id = '10000000-0000-0000-0000-000000000001';
  SELECT account_id INTO STRICT v_super_account
  FROM public.profiles WHERE user_id = '10000000-0000-0000-0000-000000000002';

  UPDATE public.profiles SET carrybee_role = 'team_lead'
  WHERE user_id = '10000000-0000-0000-0000-000000000001';
  SELECT account_role INTO STRICT v_role FROM public.profiles
  WHERE user_id = '10000000-0000-0000-0000-000000000001';
  IF v_role <> 'admin'::public.account_role_enum THEN
    RAISE EXCEPTION 'team_lead did not derive legacy admin account role';
  END IF;
  UPDATE public.profiles SET carrybee_role = 'member'
  WHERE user_id = '10000000-0000-0000-0000-000000000001';

  BEGIN
    UPDATE public.profiles SET account_id = v_super_account
    WHERE user_id = '10000000-0000-0000-0000-000000000001';
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'legacy account move unexpectedly succeeded for a member';
  END IF;

  UPDATE public.profiles SET account_id = v_member_account
  WHERE user_id = '10000000-0000-0000-0000-000000000002';
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = '10000000-0000-0000-0000-000000000002'
      AND account_id = v_member_account
      AND carrybee_role = 'super_admin' AND account_role = 'owner'
  ) THEN
    RAISE EXCEPTION 'super-admin account move or role mapping did not persist';
  END IF;
END;
$$;

-- Lead can manage ordinary members in each of two assigned teams, cannot
-- grant team-lead privilege, add a super admin, or act in a third team.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000003', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  INSERT INTO public.team_members (team_id, user_id, role_in_team)
  VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004', 'member');
  INSERT INTO public.team_members (team_id, user_id, role_in_team)
  VALUES ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000004', 'member');

  IF (SELECT count(*) FROM public.teams
      WHERE id IN ('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002')) <> 2
     OR EXISTS (SELECT 1 FROM public.teams WHERE id = '20000000-0000-0000-0000-000000000003') THEN
    RAISE EXCEPTION 'two-team lead did not see exactly their two teams';
  END IF;
  IF (SELECT count(*) FROM public.team_members
      WHERE team_id IN ('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002')) < 4
     OR EXISTS (SELECT 1 FROM public.team_members WHERE team_id = '20000000-0000-0000-0000-000000000003') THEN
    RAISE EXCEPTION 'two-team lead could not manage both teams or saw a third';
  END IF;

  BEGIN
    INSERT INTO public.team_members (team_id, user_id, role_in_team)
    VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004', 'team_lead');
    RAISE EXCEPTION 'team lead unexpectedly promoted a member';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.team_members (team_id, user_id, role_in_team)
    VALUES ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000004', 'member');
    RAISE EXCEPTION 'team lead unexpectedly wrote to a third team';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.team_members (team_id, user_id, role_in_team)
    VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002', 'member');
    RAISE EXCEPTION 'team lead unexpectedly added a super admin as a member';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.team_members (team_id, user_id, role_in_team)
    VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000006', 'member');
    RAISE EXCEPTION 'team lead unexpectedly added an inactive profile';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.team_members (team_id, user_id, role_in_team)
    VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000007', 'member');
    RAISE EXCEPTION 'team lead unexpectedly added a password-gated profile';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  UPDATE public.team_members SET role_in_team = 'viewer'
  WHERE team_id = '20000000-0000-0000-0000-000000000001'
    AND user_id = '10000000-0000-0000-0000-000000000004';
  IF NOT EXISTS (
    SELECT 1 FROM public.team_members
    WHERE team_id = '20000000-0000-0000-0000-000000000001'
      AND user_id = '10000000-0000-0000-0000-000000000004'
      AND role_in_team = 'viewer'
  ) THEN
    RAISE EXCEPTION 'team lead could not set an ordinary member to viewer';
  END IF;
  UPDATE public.team_members SET role_in_team = 'member'
  WHERE team_id = '20000000-0000-0000-0000-000000000001'
    AND user_id = '10000000-0000-0000-0000-000000000004';
END;
$$;
RESET ROLE;

-- Plain member can see only the team they belong to and cannot write either
-- teams or memberships. UPDATE/DELETE policies are checked for zero rows.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000001', 'role', 'authenticated')::text,
  TRUE
);
DO $$
DECLARE
  v_rows INTEGER;
BEGIN
  IF (SELECT count(*) FROM public.teams) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.teams WHERE id = '20000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'plain member did not see exactly their own team';
  END IF;

  UPDATE public.teams SET name = name || ' changed'
  WHERE id = '20000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'plain member updated a team'; END IF;

  DELETE FROM public.teams WHERE id = '20000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'plain member deleted a team'; END IF;

  BEGIN
    INSERT INTO public.teams (name, slug) VALUES ('Unauthorized team', 'unauthorized-team');
    RAISE EXCEPTION 'plain member inserted a team';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.team_members (team_id, user_id, role_in_team)
    VALUES ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000004', 'member');
    RAISE EXCEPTION 'plain member inserted a team membership';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  UPDATE public.team_members SET role_in_team = 'team_lead'
  WHERE team_id = '20000000-0000-0000-0000-000000000001'
    AND user_id = '10000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'plain member updated a team membership'; END IF;

  DELETE FROM public.team_members
  WHERE team_id = '20000000-0000-0000-0000-000000000001'
    AND user_id = '10000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'plain member deleted a team membership'; END IF;
END;
$$;
RESET ROLE;

-- Browser roles cannot read or write the pre-provision allow-list.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000001', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  BEGIN
    PERFORM 1 FROM public.carrybee_user_provisions;
    RAISE EXCEPTION 'authenticated role read the provision table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.carrybee_user_provisions (email, full_name, designation, carrybee_role)
    VALUES ('unauthorized@carrybee.com', 'No Access', 'Tester', 'member');
    RAISE EXCEPTION 'authenticated role inserted into the provision table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.carrybee_user_provisions SET full_name = 'No Access';
    RAISE EXCEPTION 'authenticated role updated the provision table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM public.carrybee_user_provisions;
    RAISE EXCEPTION 'authenticated role deleted from the provision table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$$;
RESET ROLE;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', TRUE);
DO $$
BEGIN
  BEGIN
    PERFORM 1 FROM public.carrybee_user_provisions;
    RAISE EXCEPTION 'anon role read the provision table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.carrybee_user_provisions (email, full_name, designation, carrybee_role)
    VALUES ('anon-no-access@carrybee.com', 'No Access', 'Tester', 'member');
    RAISE EXCEPTION 'anon role inserted into the provision table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.carrybee_user_provisions SET full_name = 'No Access';
    RAISE EXCEPTION 'anon role updated the provision table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM public.carrybee_user_provisions;
    RAISE EXCEPTION 'anon role deleted from the provision table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$$;
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', TRUE);
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.carrybee_user_provisions
    WHERE email = 'behavior-member@carrybee.com'
  ) THEN
    RAISE EXCEPTION 'service_role could not read the provision table';
  END IF;
  INSERT INTO public.carrybee_user_provisions
    (email, full_name, designation, carrybee_role)
  VALUES ('service-probe@carrybee.com', 'Service Probe', 'Tester', 'member');
  UPDATE public.carrybee_user_provisions SET full_name = 'Service Probe Updated'
  WHERE email = 'service-probe@carrybee.com';
  DELETE FROM public.carrybee_user_provisions
  WHERE email = 'service-probe@carrybee.com';
  IF EXISTS (
    SELECT 1 FROM public.carrybee_user_provisions
    WHERE email = 'service-probe@carrybee.com'
  ) THEN
    RAISE EXCEPTION 'service_role could not delete its provision test row';
  END IF;
END;
$$;
RESET ROLE;

-- The privileged seed RPC remains additive unless prune is explicitly true.
DO $$
BEGIN
  PERFORM public.carrybee_sync_memberships(
    jsonb_build_array(jsonb_build_object(
      'team_id', '20000000-0000-0000-0000-000000000001',
      'user_id', '10000000-0000-0000-0000-000000000004',
      'role_in_team', 'member'
    )),
    FALSE
  );
  IF NOT EXISTS (
       SELECT 1 FROM public.team_members
       WHERE team_id = '20000000-0000-0000-0000-000000000001'
         AND user_id = '10000000-0000-0000-0000-000000000004'
     ) OR NOT EXISTS (
       SELECT 1 FROM public.team_members
       WHERE team_id = '20000000-0000-0000-0000-000000000002'
         AND user_id = '10000000-0000-0000-0000-000000000004'
     ) THEN
    RAISE EXCEPTION 'default membership sync was not additive';
  END IF;

  PERFORM public.carrybee_sync_memberships(
    jsonb_build_array(jsonb_build_object(
      'team_id', '20000000-0000-0000-0000-000000000001',
      'user_id', '10000000-0000-0000-0000-000000000004',
      'role_in_team', 'member'
    )),
    TRUE
  );
  IF NOT EXISTS (
       SELECT 1 FROM public.team_members
       WHERE team_id = '20000000-0000-0000-0000-000000000001'
         AND user_id = '10000000-0000-0000-0000-000000000004'
     ) OR EXISTS (
       SELECT 1 FROM public.team_members
       WHERE team_id = '20000000-0000-0000-0000-000000000002'
         AND user_id = '10000000-0000-0000-0000-000000000004'
     ) THEN
    RAISE EXCEPTION 'explicit prune did not retain only requested membership';
  END IF;

  BEGIN
    PERFORM public.carrybee_sync_memberships(
      jsonb_build_array(jsonb_build_object(
        'team_id', '20000000-0000-0000-0000-000000000001',
        'user_id', '10000000-0000-0000-0000-000000000006',
        'role_in_team', 'member'
      )),
      FALSE
    );
    RAISE EXCEPTION 'service membership sync unexpectedly added an inactive profile';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    PERFORM public.carrybee_sync_memberships(
      jsonb_build_array(jsonb_build_object(
        'team_id', '20000000-0000-0000-0000-000000000001',
        'user_id', '10000000-0000-0000-0000-000000000007',
        'role_in_team', 'member'
      )),
      FALSE
    );
    RAISE EXCEPTION 'service membership sync unexpectedly added a password-gated profile';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$$;

-- Bengali is rejected even when submitted directly to the database.
DO $$
DECLARE
  v_blocked BOOLEAN := FALSE;
BEGIN
  BEGIN
    UPDATE public.profiles SET preferred_locale = 'bn'
    WHERE user_id = '10000000-0000-0000-0000-000000000001';
  EXCEPTION WHEN check_violation THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'unsupported Bengali profile locale unexpectedly succeeded';
  END IF;
END;
$$;

-- Stage 2 leaves team_id nullable while existing application clients are
-- migrated. Old writes may omit it, but any two explicitly assigned parents
-- must still agree, and account_id integrity remains strict. This probe also
-- covers same-account notification/agent compatibility when both legacy parent
-- rows omit team_id, while requiring team_members when an explicit team exists.
DO $$
DECLARE
  v_account_id UUID := current_setting('phase2.test_account_id')::UUID;
  v_user_id UUID := '10000000-0000-0000-0000-000000000001';
  v_other_account_id UUID;
  v_profile_id UUID;
BEGIN
  -- Keep the assignment notification from being suppressed as a self-assign.
  PERFORM set_config('request.jwt.claims', '{"role":"service_role"}', TRUE);

  SELECT id INTO STRICT v_profile_id
  FROM public.profiles WHERE user_id = v_user_id;
  SELECT account_id INTO STRICT v_other_account_id
  FROM public.profiles WHERE user_id = '10000000-0000-0000-0000-000000000004';

  BEGIN
    INSERT INTO public.teams (name, slug, legacy_account_id)
    VALUES ('Forbidden mapped team', 'forbidden-mapped-team', v_account_id);
    RAISE EXCEPTION 'legacy-account mapping insert unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  BEGIN
    UPDATE public.teams
    SET legacy_account_id = v_account_id
    WHERE id = '20000000-0000-0000-0000-000000000001';
    RAISE EXCEPTION 'legacy-account mapping update unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  -- Current clients do not send team_id. Keep one such contact for all
  -- compatibility writes, plus explicitly assigned contacts for mismatch
  -- probes below.
  INSERT INTO public.contacts (id, user_id, account_id, phone, name)
  VALUES (
    '30000000-0000-0000-0000-000000000101', v_user_id, v_account_id,
    '+8801999000101', 'Phase 2 nullable probe'
  );
  INSERT INTO public.contacts (id, user_id, account_id, phone, name, team_id)
  VALUES
    (
      '30000000-0000-0000-0000-000000000102', v_user_id, v_account_id,
      '+8801999000102', 'Phase 2 Team A probe',
      '20000000-0000-0000-0000-000000000001'
    ),
    (
      '30000000-0000-0000-0000-000000000103', v_user_id, v_account_id,
      '+8801999000103', 'Phase 2 Team B probe',
      '20000000-0000-0000-0000-000000000002'
    );

  -- A newly created tag with no team assignment can still be attached by the
  -- legacy client. Once both sides claim different teams, the link is denied.
  INSERT INTO public.tags (id, user_id, account_id, name)
  VALUES ('70000000-0000-0000-0000-000000000101', v_user_id, v_account_id, 'Nullable probe tag');
  INSERT INTO public.contact_tags (id, contact_id, tag_id)
  VALUES (
    '71000000-0000-0000-0000-000000000101',
    '30000000-0000-0000-0000-000000000101',
    '70000000-0000-0000-0000-000000000101'
  );
  INSERT INTO public.tags (id, user_id, account_id, name, team_id)
  VALUES (
    '70000000-0000-0000-0000-000000000102', v_user_id, v_account_id,
    'Other team probe tag', '20000000-0000-0000-0000-000000000002'
  );
  BEGIN
    INSERT INTO public.contact_tags (id, contact_id, tag_id)
    VALUES (
      '71000000-0000-0000-0000-000000000102',
      '30000000-0000-0000-0000-000000000102',
      '70000000-0000-0000-0000-000000000102'
    );
    RAISE EXCEPTION 'explicit cross-team contact/tag link unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  INSERT INTO public.tags (id, user_id, account_id, name, team_id)
  VALUES (
    '70000000-0000-0000-0000-000000000103',
    '10000000-0000-0000-0000-000000000004', v_other_account_id,
    'Other account probe tag', '20000000-0000-0000-0000-000000000001'
  );
  BEGIN
    INSERT INTO public.contact_tags (id, contact_id, tag_id)
    VALUES (
      '71000000-0000-0000-0000-000000000103',
      '30000000-0000-0000-0000-000000000101',
      '70000000-0000-0000-0000-000000000103'
    );
    RAISE EXCEPTION 'cross-account contact/tag link unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  INSERT INTO public.custom_fields
    (id, user_id, account_id, field_name, field_type)
  VALUES
    ('72000000-0000-0000-0000-000000000101', v_user_id, v_account_id,
     'Nullable probe field', 'text');
  INSERT INTO public.contact_custom_values (id, contact_id, custom_field_id, value)
  VALUES (
    '73000000-0000-0000-0000-000000000101',
    '30000000-0000-0000-0000-000000000101',
    '72000000-0000-0000-0000-000000000101',
    'legacy value'
  );
  INSERT INTO public.custom_fields
    (id, user_id, account_id, field_name, field_type, team_id)
  VALUES
    ('72000000-0000-0000-0000-000000000102', v_user_id, v_account_id,
     'Other team probe field', 'text', '20000000-0000-0000-0000-000000000002');
  BEGIN
    INSERT INTO public.contact_custom_values (id, contact_id, custom_field_id, value)
    VALUES (
      '73000000-0000-0000-0000-000000000102',
      '30000000-0000-0000-0000-000000000102',
      '72000000-0000-0000-0000-000000000102',
      'cross-team value'
    );
    RAISE EXCEPTION 'explicit cross-team contact/custom-field link unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  -- A conversation inserted by the old client omits team_id. Its assignment,
  -- notification, and agent message retain the legacy same-account path until
  -- the app supplies explicit team IDs.
  INSERT INTO public.conversations (
    id, user_id, account_id, contact_id, assigned_agent_id
  ) VALUES (
    '40000000-0000-0000-0000-000000000101', v_user_id, v_account_id,
    '30000000-0000-0000-0000-000000000101', v_user_id
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.notifications
    WHERE conversation_id = '40000000-0000-0000-0000-000000000101'
      AND user_id = v_user_id
  ) THEN
    RAISE EXCEPTION 'legacy nullable-team assignment did not create its notification';
  END IF;
  INSERT INTO public.messages (id, conversation_id, sender_type, sender_id)
  VALUES (
    '90000000-0000-0000-0000-000000000101',
    '40000000-0000-0000-0000-000000000101', 'agent', v_user_id
  );

  -- Explicit team assignments remain strict even during the nullable rollout.
  INSERT INTO public.conversations (
    id, user_id, account_id, contact_id, team_id
  ) VALUES (
    '40000000-0000-0000-0000-000000000102', v_user_id, v_account_id,
    '30000000-0000-0000-0000-000000000103',
    '20000000-0000-0000-0000-000000000002'
  );
  BEGIN
    INSERT INTO public.conversations (
      id, user_id, account_id, contact_id, team_id, assigned_agent_id
    ) VALUES (
      '40000000-0000-0000-0000-000000000103', v_user_id, v_account_id,
      '30000000-0000-0000-0000-000000000103',
      '20000000-0000-0000-0000-000000000002', v_user_id
    );
    RAISE EXCEPTION 'cross-team conversation assignment unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.notifications (
      id, account_id, user_id, conversation_id, contact_id, title
    ) VALUES (
      'c0000000-0000-0000-0000-000000000101', v_account_id, v_user_id,
      '40000000-0000-0000-0000-000000000102',
      '30000000-0000-0000-0000-000000000103', 'Unauthorized team notification'
    );
    RAISE EXCEPTION 'cross-team notification recipient unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.messages (id, conversation_id, sender_type, sender_id)
    VALUES (
      '90000000-0000-0000-0000-000000000102',
      '40000000-0000-0000-0000-000000000102', 'agent', v_user_id
    );
    RAISE EXCEPTION 'cross-team agent message unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  -- Existing client writes for team-owned parents remain usable until the app
  -- sends team_id; their account_id and any explicit team references are still
  -- checked by the database triggers.
  INSERT INTO public.pipelines (id, user_id, account_id, name)
  VALUES ('50000000-0000-0000-0000-000000000101', v_user_id, v_account_id, 'Nullable probe pipeline');
  INSERT INTO public.pipeline_stages (id, pipeline_id, name)
  VALUES ('51000000-0000-0000-0000-000000000101', '50000000-0000-0000-0000-000000000101', 'Probe stage');
  INSERT INTO public.deals (
    id, user_id, account_id, pipeline_id, stage_id, contact_id, assigned_to, title
  ) VALUES (
    '60000000-0000-0000-0000-000000000101', v_user_id, v_account_id,
    '50000000-0000-0000-0000-000000000101', '51000000-0000-0000-0000-000000000101',
    '30000000-0000-0000-0000-000000000101', v_profile_id, 'Nullable probe deal'
  );

  INSERT INTO public.broadcasts (id, user_id, account_id, name, template_name)
  VALUES ('80000000-0000-0000-0000-000000000101', v_user_id, v_account_id, 'Nullable probe broadcast', 'probe');
  INSERT INTO public.broadcast_recipients (id, broadcast_id, contact_id)
  VALUES (
    '81000000-0000-0000-0000-000000000101',
    '80000000-0000-0000-0000-000000000101',
    '30000000-0000-0000-0000-000000000101'
  );

  INSERT INTO public.automations (id, user_id, account_id, name, trigger_type)
  VALUES ('a0000000-0000-0000-0000-000000000101', v_user_id, v_account_id, 'Nullable probe automation', 'manual');
  INSERT INTO public.automation_logs (
    id, automation_id, user_id, account_id, contact_id, trigger_event, status
  ) VALUES (
    'a2000000-0000-0000-0000-000000000101',
    'a0000000-0000-0000-0000-000000000101', v_user_id, v_account_id,
    '30000000-0000-0000-0000-000000000101', 'manual', 'success'
  );

  INSERT INTO public.flows (id, user_id, account_id, name, trigger_type)
  VALUES ('b0000000-0000-0000-0000-000000000101', v_user_id, v_account_id, 'Nullable probe flow', 'manual');
  INSERT INTO public.flow_runs (
    id, flow_id, user_id, account_id, contact_id, conversation_id
  ) VALUES (
    'b2000000-0000-0000-0000-000000000101',
    'b0000000-0000-0000-0000-000000000101', v_user_id, v_account_id,
    '30000000-0000-0000-0000-000000000101', '40000000-0000-0000-0000-000000000101'
  );
END;
$$;


-- Stage 3 fixtures: the same synthetic account retains its legacy rows, while
-- each explicit team has distinct CRM parents, children, and a current member.
SELECT set_config(
  'phase2.multi_account_id',
  (SELECT account_id::text FROM public.profiles
   WHERE user_id = '10000000-0000-0000-0000-000000000005'),
  TRUE
);
SELECT set_config(
  'phase2.super_account_id',
  (SELECT account_id::text FROM public.profiles
   WHERE user_id = '10000000-0000-0000-0000-000000000002'),
  TRUE
);
SELECT set_config(
  'phase2.team_c_account_id',
  (SELECT account_id::text FROM public.profiles
   WHERE user_id = '10000000-0000-0000-0000-000000000009'),
  TRUE
);
SELECT set_config(
  'phase2.other_account_id',
  (SELECT account_id::text FROM public.profiles
   WHERE user_id = '10000000-0000-0000-0000-000000000004'),
  TRUE
);

DO $$
DECLARE
  v_account_a UUID := current_setting('phase2.test_account_id')::UUID;
  v_account_c UUID := current_setting('phase2.team_c_account_id')::UUID;
  v_user_a UUID := '10000000-0000-0000-0000-000000000001';
  v_user_c UUID := '10000000-0000-0000-0000-000000000009';
BEGIN
  PERFORM set_config('request.jwt.claims', '{"role":"service_role"}', TRUE);

  -- The preceding membership-sync probe intentionally pruned the global roster
  -- to one row. Restore the full Stage 3 fixture roster before team-scoped RLS
  -- checks, preserving the remaining Team A membership for user 4. Temporarily
  -- ready users 6 and 7 for the trusted sync, then restore their inactive and
  -- password-gated states so the access checks can verify live revocation.
  UPDATE public.profiles
  SET is_active = TRUE, force_password_change = FALSE
  WHERE user_id IN (
    '10000000-0000-0000-0000-000000000006',
    '10000000-0000-0000-0000-000000000007'
  );
  PERFORM public.carrybee_sync_memberships(
    jsonb_build_array(
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000001', 'user_id', '10000000-0000-0000-0000-000000000001', 'role_in_team', 'member'),
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000001', 'user_id', '10000000-0000-0000-0000-000000000003', 'role_in_team', 'team_lead'),
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000002', 'user_id', '10000000-0000-0000-0000-000000000003', 'role_in_team', 'team_lead'),
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000001', 'user_id', '10000000-0000-0000-0000-000000000005', 'role_in_team', 'member'),
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000002', 'user_id', '10000000-0000-0000-0000-000000000005', 'role_in_team', 'member'),
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000001', 'user_id', '10000000-0000-0000-0000-000000000006', 'role_in_team', 'member'),
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000001', 'user_id', '10000000-0000-0000-0000-000000000007', 'role_in_team', 'member'),
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000001', 'user_id', '10000000-0000-0000-0000-000000000008', 'role_in_team', 'viewer'),
      jsonb_build_object('team_id', '20000000-0000-0000-0000-000000000003', 'user_id', '10000000-0000-0000-0000-000000000009', 'role_in_team', 'member')
    ),
    FALSE
  );
  UPDATE public.profiles SET is_active = FALSE
  WHERE user_id = '10000000-0000-0000-0000-000000000006';
  UPDATE public.profiles SET force_password_change = TRUE
  WHERE user_id = '10000000-0000-0000-0000-000000000007';

  -- Team-specific contacts; Team B's conversation/contact pair was created
  -- above as part of the parent-consistency probes.
  INSERT INTO public.contacts (id, user_id, account_id, phone, name, team_id)
  VALUES (
    '30000000-0000-0000-0000-000000000106', v_user_c, v_account_c,
    '+8801999000106', 'Phase 2 Team C contact', '20000000-0000-0000-0000-000000000003'
  );

  INSERT INTO public.conversations (id, user_id, account_id, contact_id, team_id)
  VALUES
    ('40000000-0000-0000-0000-000000000104', v_user_a, v_account_a,
     '30000000-0000-0000-0000-000000000102', '20000000-0000-0000-0000-000000000001'),
    ('40000000-0000-0000-0000-000000000105', v_user_c, v_account_c,
     '30000000-0000-0000-0000-000000000106', '20000000-0000-0000-0000-000000000003');

  INSERT INTO public.messages (id, conversation_id, sender_type, content_text)
  VALUES
    ('90000000-0000-0000-0000-000000000201', '40000000-0000-0000-0000-000000000104', 'customer', 'Team A message'),
    ('90000000-0000-0000-0000-000000000202', '40000000-0000-0000-0000-000000000102', 'customer', 'Team B message'),
    ('90000000-0000-0000-0000-000000000203', '40000000-0000-0000-0000-000000000105', 'customer', 'Team C message');
  INSERT INTO public.message_reactions
    (id, message_id, conversation_id, actor_type, emoji)
  VALUES
    ('d0000000-0000-0000-0000-000000000201', '90000000-0000-0000-0000-000000000201', '40000000-0000-0000-0000-000000000104', 'customer', '👍'),
    ('d0000000-0000-0000-0000-000000000202', '90000000-0000-0000-0000-000000000202', '40000000-0000-0000-0000-000000000102', 'customer', '👍'),
    ('d0000000-0000-0000-0000-000000000203', '90000000-0000-0000-0000-000000000203', '40000000-0000-0000-0000-000000000105', 'customer', '👍');

  INSERT INTO public.pipelines (id, user_id, account_id, name, team_id)
  VALUES
    ('50000000-0000-0000-0000-000000000102', v_user_a, v_account_a, 'Team A pipeline', '20000000-0000-0000-0000-000000000001'),
    ('50000000-0000-0000-0000-000000000103', v_user_a, v_account_a, 'Team B pipeline', '20000000-0000-0000-0000-000000000002'),
    ('50000000-0000-0000-0000-000000000104', v_user_c, v_account_c, 'Team C pipeline', '20000000-0000-0000-0000-000000000003');
  INSERT INTO public.pipeline_stages (id, pipeline_id, name, position)
  VALUES
    ('51000000-0000-0000-0000-000000000102', '50000000-0000-0000-0000-000000000102', 'Team A stage', 1),
    ('51000000-0000-0000-0000-000000000103', '50000000-0000-0000-0000-000000000103', 'Team B stage', 1),
    ('51000000-0000-0000-0000-000000000104', '50000000-0000-0000-0000-000000000104', 'Team C stage', 1);
  INSERT INTO public.deals
    (id, user_id, account_id, pipeline_id, stage_id, contact_id, conversation_id, title, team_id)
  VALUES
    ('60000000-0000-0000-0000-000000000102', v_user_a, v_account_a,
     '50000000-0000-0000-0000-000000000102', '51000000-0000-0000-0000-000000000102',
     '30000000-0000-0000-0000-000000000102', '40000000-0000-0000-0000-000000000104',
     'Team A deal', '20000000-0000-0000-0000-000000000001'),
    ('60000000-0000-0000-0000-000000000103', v_user_a, v_account_a,
     '50000000-0000-0000-0000-000000000103', '51000000-0000-0000-0000-000000000103',
     '30000000-0000-0000-0000-000000000103', '40000000-0000-0000-0000-000000000102',
     'Team B deal', '20000000-0000-0000-0000-000000000002'),
    ('60000000-0000-0000-0000-000000000104', v_user_c, v_account_c,
     '50000000-0000-0000-0000-000000000104', '51000000-0000-0000-0000-000000000104',
     '30000000-0000-0000-0000-000000000106', '40000000-0000-0000-0000-000000000105',
     'Team C deal', '20000000-0000-0000-0000-000000000003');

  INSERT INTO public.tags (id, user_id, account_id, name, team_id)
  VALUES
    ('70000000-0000-0000-0000-000000000104', v_user_a, v_account_a, 'Team A tag', '20000000-0000-0000-0000-000000000001'),
    ('70000000-0000-0000-0000-000000000105', v_user_a, v_account_a, 'Team B tag', '20000000-0000-0000-0000-000000000002'),
    ('70000000-0000-0000-0000-000000000106', v_user_c, v_account_c, 'Team C tag', '20000000-0000-0000-0000-000000000003');
  INSERT INTO public.contact_tags (id, contact_id, tag_id)
  VALUES
    ('71000000-0000-0000-0000-000000000104', '30000000-0000-0000-0000-000000000102', '70000000-0000-0000-0000-000000000104'),
    ('71000000-0000-0000-0000-000000000105', '30000000-0000-0000-0000-000000000103', '70000000-0000-0000-0000-000000000105'),
    ('71000000-0000-0000-0000-000000000106', '30000000-0000-0000-0000-000000000106', '70000000-0000-0000-0000-000000000106');

  INSERT INTO public.custom_fields (id, user_id, account_id, field_name, field_type, team_id)
  VALUES
    ('72000000-0000-0000-0000-000000000104', v_user_a, v_account_a, 'Team A field', 'text', '20000000-0000-0000-0000-000000000001'),
    ('72000000-0000-0000-0000-000000000105', v_user_a, v_account_a, 'Team B field', 'text', '20000000-0000-0000-0000-000000000002'),
    ('72000000-0000-0000-0000-000000000106', v_user_c, v_account_c, 'Team C field', 'text', '20000000-0000-0000-0000-000000000003');
  INSERT INTO public.contact_custom_values (id, contact_id, custom_field_id, value)
  VALUES
    ('73000000-0000-0000-0000-000000000104', '30000000-0000-0000-0000-000000000102', '72000000-0000-0000-0000-000000000104', 'A value'),
    ('73000000-0000-0000-0000-000000000105', '30000000-0000-0000-0000-000000000103', '72000000-0000-0000-0000-000000000105', 'B value'),
    ('73000000-0000-0000-0000-000000000106', '30000000-0000-0000-0000-000000000106', '72000000-0000-0000-0000-000000000106', 'C value');
  INSERT INTO public.contact_notes (id, contact_id, user_id, account_id, note_text)
  VALUES
    ('74000000-0000-0000-0000-000000000104', '30000000-0000-0000-0000-000000000102', v_user_a, v_account_a, 'Team A note'),
    ('74000000-0000-0000-0000-000000000105', '30000000-0000-0000-0000-000000000103', v_user_a, v_account_a, 'Team B note'),
    ('74000000-0000-0000-0000-000000000106', '30000000-0000-0000-0000-000000000106', v_user_c, v_account_c, 'Team C note');

  INSERT INTO public.broadcasts (id, user_id, account_id, name, template_name, team_id)
  VALUES
    ('80000000-0000-0000-0000-000000000102', v_user_a, v_account_a, 'Team A broadcast', 'probe', '20000000-0000-0000-0000-000000000001'),
    ('80000000-0000-0000-0000-000000000103', v_user_a, v_account_a, 'Team B broadcast', 'probe', '20000000-0000-0000-0000-000000000002'),
    ('80000000-0000-0000-0000-000000000104', v_user_c, v_account_c, 'Team C broadcast', 'probe', '20000000-0000-0000-0000-000000000003');
  UPDATE public.broadcasts
  SET delivery_lease_until = '2100-01-01 00:00:00+00'::TIMESTAMPTZ
  WHERE id IN (
    '80000000-0000-0000-0000-000000000102',
    '80000000-0000-0000-0000-000000000103'
  );
  INSERT INTO public.broadcast_recipients (id, broadcast_id, contact_id)
  VALUES
    ('81000000-0000-0000-0000-000000000102', '80000000-0000-0000-0000-000000000102', '30000000-0000-0000-0000-000000000102'),
    ('81000000-0000-0000-0000-000000000103', '80000000-0000-0000-0000-000000000103', '30000000-0000-0000-0000-000000000103'),
    ('81000000-0000-0000-0000-000000000104', '80000000-0000-0000-0000-000000000104', '30000000-0000-0000-0000-000000000106');

  INSERT INTO public.automations (id, user_id, account_id, name, trigger_type, team_id)
  VALUES
    ('a0000000-0000-0000-0000-000000000102', v_user_a, v_account_a, 'Team A automation', 'manual', '20000000-0000-0000-0000-000000000001'),
    ('a0000000-0000-0000-0000-000000000103', v_user_a, v_account_a, 'Team B automation', 'manual', '20000000-0000-0000-0000-000000000002'),
    ('a0000000-0000-0000-0000-000000000104', v_user_c, v_account_c, 'Team C automation', 'manual', '20000000-0000-0000-0000-000000000003');
  INSERT INTO public.automation_steps (id, automation_id, step_type, step_config, position)
  VALUES
    ('a1000000-0000-0000-0000-000000000102', 'a0000000-0000-0000-0000-000000000102', 'send_message', '{}', 1),
    ('a1000000-0000-0000-0000-000000000103', 'a0000000-0000-0000-0000-000000000103', 'send_message', '{}', 1),
    ('a1000000-0000-0000-0000-000000000104', 'a0000000-0000-0000-0000-000000000104', 'send_message', '{}', 1);
  INSERT INTO public.automation_logs
    (id, automation_id, user_id, account_id, contact_id, trigger_event, status)
  VALUES
    ('a2000000-0000-0000-0000-000000000102', 'a0000000-0000-0000-0000-000000000102', v_user_a, v_account_a, '30000000-0000-0000-0000-000000000102', 'manual', 'success'),
    ('a2000000-0000-0000-0000-000000000103', 'a0000000-0000-0000-0000-000000000103', v_user_a, v_account_a, '30000000-0000-0000-0000-000000000103', 'manual', 'success'),
    ('a2000000-0000-0000-0000-000000000104', 'a0000000-0000-0000-0000-000000000104', v_user_c, v_account_c, '30000000-0000-0000-0000-000000000106', 'manual', 'success');

  INSERT INTO public.flows (id, user_id, account_id, name, trigger_type, team_id)
  VALUES
    ('b0000000-0000-0000-0000-000000000102', v_user_a, v_account_a, 'Team A flow', 'manual', '20000000-0000-0000-0000-000000000001'),
    ('b0000000-0000-0000-0000-000000000103', v_user_a, v_account_a, 'Team B flow', 'manual', '20000000-0000-0000-0000-000000000002'),
    ('b0000000-0000-0000-0000-000000000104', v_user_c, v_account_c, 'Team C flow', 'manual', '20000000-0000-0000-0000-000000000003');
  INSERT INTO public.flow_nodes (id, flow_id, node_key, node_type, config)
  VALUES
    ('b1000000-0000-0000-0000-000000000102', 'b0000000-0000-0000-0000-000000000102', 'start', 'start', '{}'),
    ('b1000000-0000-0000-0000-000000000103', 'b0000000-0000-0000-0000-000000000103', 'start', 'start', '{}'),
    ('b1000000-0000-0000-0000-000000000104', 'b0000000-0000-0000-0000-000000000104', 'start', 'start', '{}');
  INSERT INTO public.flow_runs
    (id, flow_id, user_id, account_id, contact_id, conversation_id, current_node_key)
  VALUES
    ('b2000000-0000-0000-0000-000000000102', 'b0000000-0000-0000-0000-000000000102', v_user_a, v_account_a, '30000000-0000-0000-0000-000000000102', '40000000-0000-0000-0000-000000000104', 'start'),
    ('b2000000-0000-0000-0000-000000000103', 'b0000000-0000-0000-0000-000000000103', v_user_a, v_account_a, '30000000-0000-0000-0000-000000000103', '40000000-0000-0000-0000-000000000102', 'start'),
    ('b2000000-0000-0000-0000-000000000104', 'b0000000-0000-0000-0000-000000000104', v_user_c, v_account_c, '30000000-0000-0000-0000-000000000106', '40000000-0000-0000-0000-000000000105', 'start');
  INSERT INTO public.flow_run_events (id, flow_run_id, event_type, node_key, payload)
  VALUES
    ('b3000000-0000-0000-0000-000000000102', 'b2000000-0000-0000-0000-000000000102', 'started', 'start', '{}'),
    ('b3000000-0000-0000-0000-000000000103', 'b2000000-0000-0000-0000-000000000103', 'started', 'start', '{}'),
    ('b3000000-0000-0000-0000-000000000104', 'b2000000-0000-0000-0000-000000000104', 'started', 'start', '{}');

  INSERT INTO public.webhook_endpoints (id, account_id, created_by, url, secret, team_id)
  VALUES
    ('c1000000-0000-0000-0000-000000000102', v_account_a, v_user_a, 'https://a.example.invalid/hook', 'cipher-a', '20000000-0000-0000-0000-000000000001'),
    ('c1000000-0000-0000-0000-000000000103', v_account_a, v_user_a, 'https://b.example.invalid/hook', 'cipher-b', '20000000-0000-0000-0000-000000000002'),
    ('c1000000-0000-0000-0000-000000000104', v_account_c, v_user_c, 'https://c.example.invalid/hook', 'cipher-c', '20000000-0000-0000-0000-000000000003');

  INSERT INTO public.notifications
    (id, account_id, user_id, conversation_id, contact_id, title, body)
  VALUES
    ('c0000000-0000-0000-0000-000000000102', v_account_a, v_user_a, '40000000-0000-0000-0000-000000000104', '30000000-0000-0000-0000-000000000102', 'Team A notification', 'A'),
    ('c0000000-0000-0000-0000-000000000103', v_account_a, '10000000-0000-0000-0000-000000000005', '40000000-0000-0000-0000-000000000102', '30000000-0000-0000-0000-000000000103', 'Team B notification', 'B'),
    ('c0000000-0000-0000-0000-000000000104', v_account_c, v_user_c, '40000000-0000-0000-0000-000000000105', '30000000-0000-0000-0000-000000000106', 'Team C notification', 'C'),
    ('c0000000-0000-0000-0000-000000000105', v_account_a, '10000000-0000-0000-0000-000000000005', '40000000-0000-0000-0000-000000000104', '30000000-0000-0000-0000-000000000102', 'Team A multi-member notification', 'A');

  INSERT INTO public.member_presence (user_id, account_id, status)
  SELECT p.user_id, p.account_id, 'online'
  FROM public.profiles AS p
  WHERE p.user_id IN (
    '10000000-0000-0000-0000-000000000002',
    '10000000-0000-0000-0000-000000000005',
    '10000000-0000-0000-0000-000000000006',
    '10000000-0000-0000-0000-000000000007',
    '10000000-0000-0000-0000-000000000009'
  );

  INSERT INTO storage.objects (bucket_id, name)
  VALUES ('flow-media', 'phase2-test/team-a/object.bin');
END;
$$;

-- The single-team member gets only Team A, even though all three teams share
-- legacy-compatible tables and account IDs may recur across parent/child rows.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000001', 'role', 'authenticated')::text,
  TRUE
);
DO $$
DECLARE
  v_rows INTEGER;
BEGIN
  IF NOT public.is_active_user()
     OR NOT public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR public.can_read_team('20000000-0000-0000-0000-000000000002')
     OR public.can_read_team('20000000-0000-0000-0000-000000000003') THEN
    RAISE EXCEPTION 'single-team member received the wrong current team union';
  END IF;
  IF (SELECT count(*) FROM public.teams) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.teams WHERE id = '20000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'single-team member did not see only Team A metadata';
  END IF;

  IF (SELECT count(*) FROM public.contacts
      WHERE id IN ('30000000-0000-0000-0000-000000000102', '30000000-0000-0000-0000-000000000103', '30000000-0000-0000-0000-000000000106')) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.contacts WHERE id = '30000000-0000-0000-0000-000000000102') THEN
    RAISE EXCEPTION 'single-team contact read did not isolate Team A';
  END IF;
  IF (SELECT count(*) FROM public.conversations
      WHERE id IN ('40000000-0000-0000-0000-000000000104', '40000000-0000-0000-0000-000000000102', '40000000-0000-0000-0000-000000000105')) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.conversations WHERE id = '40000000-0000-0000-0000-000000000104') THEN
    RAISE EXCEPTION 'single-team conversation read did not isolate Team A';
  END IF;
  IF (SELECT count(*) FROM public.messages
      WHERE id IN ('90000000-0000-0000-0000-000000000201', '90000000-0000-0000-0000-000000000202', '90000000-0000-0000-0000-000000000203')) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.messages WHERE id = '90000000-0000-0000-0000-000000000201') THEN
    RAISE EXCEPTION 'message parent policy leaked another team';
  END IF;
  IF (SELECT count(*) FROM public.message_reactions
      WHERE id IN ('d0000000-0000-0000-0000-000000000201', 'd0000000-0000-0000-0000-000000000202', 'd0000000-0000-0000-0000-000000000203')) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.message_reactions WHERE id = 'd0000000-0000-0000-0000-000000000201') THEN
    RAISE EXCEPTION 'message reaction parent policy leaked another team';
  END IF;
  INSERT INTO public.message_reactions
    (id, message_id, conversation_id, actor_type, actor_id, emoji)
  VALUES (
    'd0000000-0000-0000-0000-000000000204',
    '90000000-0000-0000-0000-000000000201',
    '40000000-0000-0000-0000-000000000104',
    'agent', auth.uid(), '🎉'
  );
  BEGIN
    INSERT INTO public.message_reactions
      (id, message_id, conversation_id, actor_type, actor_id, emoji)
    VALUES (
      'd0000000-0000-0000-0000-000000000205',
      '90000000-0000-0000-0000-000000000202',
      '40000000-0000-0000-0000-000000000102',
      'agent', auth.uid(), '🚫'
    );
    RAISE EXCEPTION 'Team A member reacted to a Team B message';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  IF (SELECT count(*) FROM public.pipelines
      WHERE id IN ('50000000-0000-0000-0000-000000000102', '50000000-0000-0000-0000-000000000103', '50000000-0000-0000-0000-000000000104')) <> 1
     OR (SELECT count(*) FROM public.pipeline_stages
         WHERE id IN ('51000000-0000-0000-0000-000000000102', '51000000-0000-0000-0000-000000000103', '51000000-0000-0000-0000-000000000104')) <> 1
     OR (SELECT count(*) FROM public.deals
         WHERE id IN ('60000000-0000-0000-0000-000000000102', '60000000-0000-0000-0000-000000000103', '60000000-0000-0000-0000-000000000104')) <> 1 THEN
    RAISE EXCEPTION 'pipeline, stage, or deal RLS leaked another team';
  END IF;
  IF (SELECT count(*) FROM public.contact_tags
      WHERE id IN ('71000000-0000-0000-0000-000000000104', '71000000-0000-0000-0000-000000000105', '71000000-0000-0000-0000-000000000106')) <> 1
     OR (SELECT count(*) FROM public.contact_custom_values
         WHERE id IN ('73000000-0000-0000-0000-000000000104', '73000000-0000-0000-0000-000000000105', '73000000-0000-0000-0000-000000000106')) <> 1
     OR (SELECT count(*) FROM public.contact_notes
         WHERE id IN ('74000000-0000-0000-0000-000000000104', '74000000-0000-0000-0000-000000000105', '74000000-0000-0000-0000-000000000106')) <> 1 THEN
    RAISE EXCEPTION 'contact child policies leaked another team';
  END IF;
  IF (SELECT count(*) FROM public.broadcasts
      WHERE id IN ('80000000-0000-0000-0000-000000000102', '80000000-0000-0000-0000-000000000103', '80000000-0000-0000-0000-000000000104')) <> 1
     OR (SELECT count(*) FROM public.broadcast_recipients
         WHERE id IN ('81000000-0000-0000-0000-000000000102', '81000000-0000-0000-0000-000000000103', '81000000-0000-0000-0000-000000000104')) <> 1 THEN
    RAISE EXCEPTION 'broadcast or recipient policy leaked another team';
  END IF;
  IF (SELECT count(*) FROM public.automations
      WHERE id IN ('a0000000-0000-0000-0000-000000000102', 'a0000000-0000-0000-0000-000000000103', 'a0000000-0000-0000-0000-000000000104')) <> 1
     OR (SELECT count(*) FROM public.automation_steps
         WHERE id IN ('a1000000-0000-0000-0000-000000000102', 'a1000000-0000-0000-0000-000000000103', 'a1000000-0000-0000-0000-000000000104')) <> 1
     OR (SELECT count(*) FROM public.automation_logs
         WHERE id IN ('a2000000-0000-0000-0000-000000000102', 'a2000000-0000-0000-0000-000000000103', 'a2000000-0000-0000-0000-000000000104')) <> 1 THEN
    RAISE EXCEPTION 'automation parent/child policy leaked another team';
  END IF;
  IF (SELECT count(*) FROM public.flows
      WHERE id IN ('b0000000-0000-0000-0000-000000000102', 'b0000000-0000-0000-0000-000000000103', 'b0000000-0000-0000-0000-000000000104')) <> 1
     OR (SELECT count(*) FROM public.flow_nodes
         WHERE id IN ('b1000000-0000-0000-0000-000000000102', 'b1000000-0000-0000-0000-000000000103', 'b1000000-0000-0000-0000-000000000104')) <> 1
     OR (SELECT count(*) FROM public.flow_runs
         WHERE id IN ('b2000000-0000-0000-0000-000000000102', 'b2000000-0000-0000-0000-000000000103', 'b2000000-0000-0000-0000-000000000104')) <> 1
     OR (SELECT count(*) FROM public.flow_run_events
         WHERE id IN ('b3000000-0000-0000-0000-000000000102', 'b3000000-0000-0000-0000-000000000103', 'b3000000-0000-0000-0000-000000000104')) <> 1 THEN
    RAISE EXCEPTION 'flow parent/runtime child policy leaked another team';
  END IF;
  IF (SELECT count(*) FROM public.webhook_endpoints
      WHERE id IN ('c1000000-0000-0000-0000-000000000102', 'c1000000-0000-0000-0000-000000000103', 'c1000000-0000-0000-0000-000000000104')) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.webhook_endpoints WHERE id = 'c1000000-0000-0000-0000-000000000102') THEN
    RAISE EXCEPTION 'webhook endpoint policy leaked another team';
  END IF;

  IF (SELECT count(*) FROM public.team_members WHERE team_id = '20000000-0000-0000-0000-000000000001') <> 5
     OR EXISTS (SELECT 1 FROM public.team_members WHERE user_id IN ('10000000-0000-0000-0000-000000000006', '10000000-0000-0000-0000-000000000007'))
     OR public.phase2_can_read_team_member('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000005') THEN
    RAISE EXCEPTION 'team roster exposed gated/inactive members or a different team';
  END IF;
  IF (SELECT count(*) FROM public.phase2_team_roster('20000000-0000-0000-0000-000000000001')) <> 5
     OR EXISTS (
       SELECT 1 FROM public.phase2_team_roster('20000000-0000-0000-0000-000000000001')
       WHERE user_id IN ('10000000-0000-0000-0000-000000000006', '10000000-0000-0000-0000-000000000007')
     ) THEN
    RAISE EXCEPTION 'safe roster RPC returned inactive or password-gated profiles';
  END IF;
  IF EXISTS (SELECT 1 FROM public.profiles WHERE user_id <> auth.uid()) THEN
    RAISE EXCEPTION 'full profile SELECT exposed another user''s private fields';
  END IF;
  IF EXISTS (
       SELECT 1 FROM public.accounts
       WHERE id = current_setting('phase2.other_account_id')::UUID
     ) THEN
    RAISE EXCEPTION 'legacy account RLS exposed a different account';
  END IF;

  IF (SELECT count(*) FROM public.notifications
      WHERE id IN ('c0000000-0000-0000-0000-000000000102', 'c0000000-0000-0000-0000-000000000103', 'c0000000-0000-0000-0000-000000000104')) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.notifications WHERE id = 'c0000000-0000-0000-0000-000000000102') THEN
    RAISE EXCEPTION 'notification rows were not restricted to own active-team records';
  END IF;
  IF NOT public.phase2_can_read_presence('10000000-0000-0000-0000-000000000005')
     OR public.phase2_can_read_presence('10000000-0000-0000-0000-000000000002')
     OR public.phase2_can_read_presence('10000000-0000-0000-0000-000000000006')
     OR public.phase2_can_read_presence('10000000-0000-0000-0000-000000000007')
     OR (SELECT count(*) FROM public.member_presence
         WHERE user_id IN ('10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000006', '10000000-0000-0000-0000-000000000007', '10000000-0000-0000-0000-000000000009')) <> 1 THEN
    RAISE EXCEPTION 'presence escaped the shared-active-team boundary';
  END IF;

  IF (SELECT count(*) FROM public.filter_contacts_by_tags(
        ARRAY['70000000-0000-0000-0000-000000000104'::UUID], NULL, 25, 0
      )) <> 1
     OR (SELECT count(*) FROM public.filter_contacts_by_tags(
        ARRAY['70000000-0000-0000-0000-000000000105'::UUID], NULL, 25, 0
      )) <> 0 THEN
    RAISE EXCEPTION 'tag-filter invoker RPC escaped team RLS';
  END IF;
  IF public.dashboard_overview(30, 'UTC') IS NULL THEN
    RAISE EXCEPTION 'team-RLS dashboard invoker returned no JSON result';
  END IF;
  BEGIN
    PERFORM public.replace_flow_nodes('b0000000-0000-0000-0000-000000000103', '[]'::JSONB);
    RAISE EXCEPTION 'flow writer RPC modified a different team';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  IF public.broadcast_delivery_in_flight('80000000-0000-0000-0000-000000000103') THEN
    RAISE EXCEPTION 'broadcast status RPC disclosed a different team';
  END IF;
  IF public.acquire_broadcast_delivery_lease('80000000-0000-0000-0000-000000000103') IS NOT NULL THEN
    RAISE EXCEPTION 'broadcast lease RPC acquired a different team''s lease';
  END IF;
  IF public.renew_broadcast_delivery_lease(
       '80000000-0000-0000-0000-000000000102',
       '2100-01-01 00:00:00+00'::TIMESTAMPTZ
     ) IS NULL THEN
    RAISE EXCEPTION 'authorized team member could not renew the team broadcast lease';
  END IF;
  IF public.renew_broadcast_delivery_lease(
       '80000000-0000-0000-0000-000000000103',
       '2100-01-01 00:00:00+00'::TIMESTAMPTZ
     ) IS NOT NULL THEN
    RAISE EXCEPTION 'broadcast lease RPC renewed a different team''s lease';
  END IF;
  PERFORM public.touch_presence('away');
  IF NOT EXISTS (SELECT 1 FROM public.member_presence WHERE user_id = auth.uid() AND status = 'away') THEN
    RAISE EXCEPTION 'touch_presence did not upsert the authenticated user''s own row';
  END IF;

  INSERT INTO public.contacts (id, user_id, account_id, phone, name, team_id)
  VALUES (
    '30000000-0000-0000-0000-000000000201', auth.uid(),
    current_setting('phase2.test_account_id')::UUID, '+8801999000201',
    'Member A new contact', '20000000-0000-0000-0000-000000000001'
  );
  UPDATE public.contacts SET name = 'Member A updated contact'
  WHERE id = '30000000-0000-0000-0000-000000000102';
  IF NOT EXISTS (
    SELECT 1 FROM public.contacts
    WHERE id = '30000000-0000-0000-0000-000000000102'
      AND name = 'Member A updated contact'
  ) THEN
    RAISE EXCEPTION 'team member could not update a parent row in their team';
  END IF;

  UPDATE public.contact_notes SET note_text = 'Team A note updated'
  WHERE id = '74000000-0000-0000-0000-000000000104';
  IF NOT EXISTS (
    SELECT 1 FROM public.contact_notes
    WHERE id = '74000000-0000-0000-0000-000000000104'
      AND note_text = 'Team A note updated'
  ) THEN
    RAISE EXCEPTION 'team member could not update note text in their team';
  END IF;
  INSERT INTO public.contact_notes (id, contact_id, user_id, account_id, note_text)
  VALUES (
    '74000000-0000-0000-0000-000000000107',
    '30000000-0000-0000-0000-000000000102', auth.uid(),
    current_setting('phase2.test_account_id')::UUID, 'Member A new note'
  );
  BEGIN
    INSERT INTO public.contact_notes (id, contact_id, user_id, account_id, note_text)
    VALUES (
      '74000000-0000-0000-0000-000000000108',
      '30000000-0000-0000-0000-000000000102',
      '10000000-0000-0000-0000-000000000005',
      current_setting('phase2.test_account_id')::UUID, 'Forged author note'
    );
    RAISE EXCEPTION 'team member forged another note author';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  UPDATE public.contact_notes SET note_text = 'forged Team B note update'
  WHERE id = '74000000-0000-0000-0000-000000000105';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'Team A member updated a Team B note'; END IF;

  UPDATE public.notifications SET read_at = now()
  WHERE id = 'c0000000-0000-0000-0000-000000000102';
  IF NOT EXISTS (
    SELECT 1 FROM public.notifications
    WHERE id = 'c0000000-0000-0000-0000-000000000102' AND read_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'recipient could not mark their own notification read';
  END IF;
  BEGIN
    UPDATE public.notifications SET title = 'forged title'
    WHERE id = 'c0000000-0000-0000-0000-000000000102';
    RAISE EXCEPTION 'browser rewrote immutable notification content';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  UPDATE public.notifications SET read_at = now()
  WHERE id = 'c0000000-0000-0000-0000-000000000103';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'Team A member marked a Team B notification read'; END IF;

  UPDATE public.contacts SET name = 'forged update'
  WHERE id = '30000000-0000-0000-0000-000000000103';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'Team A member updated a Team B contact'; END IF;
  DELETE FROM public.contacts WHERE id = '30000000-0000-0000-0000-000000000106';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'Team A member deleted a Team C contact'; END IF;

  BEGIN
    INSERT INTO public.contacts (id, user_id, account_id, phone, name, team_id)
    VALUES (
      '30000000-0000-0000-0000-000000000202', auth.uid(),
      current_setting('phase2.other_account_id')::UUID, '+8801999000202',
      'Forged account contact', '20000000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'team member forged account_id on a new contact';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.contacts (id, user_id, account_id, phone, name, team_id)
    VALUES (
      '30000000-0000-0000-0000-000000000203', '10000000-0000-0000-0000-000000000005',
      current_setting('phase2.test_account_id')::UUID, '+8801999000203',
      'Forged creator contact', '20000000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'team member forged user_id on a new contact';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.contacts (id, user_id, account_id, phone, name)
    VALUES (
      '30000000-0000-0000-0000-000000000204', auth.uid(),
      current_setting('phase2.test_account_id')::UUID, '+8801999000204',
      'Missing team contact'
    );
    RAISE EXCEPTION 'browser inserted a parent without explicit team_id';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.contacts (id, user_id, account_id, phone, name, team_id)
    VALUES (
      '30000000-0000-0000-0000-000000000205', auth.uid(),
      current_setting('phase2.test_account_id')::UUID, '+8801999000205',
      'Cross-team contact', '20000000-0000-0000-0000-000000000002'
    );
    RAISE EXCEPTION 'Team A member inserted a Team B contact';
  EXCEPTION WHEN insufficient_privilege OR foreign_key_violation THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.conversations (id, user_id, account_id, contact_id, team_id)
    VALUES (
      '40000000-0000-0000-0000-000000000201', auth.uid(),
      current_setting('phase2.test_account_id')::UUID,
      '30000000-0000-0000-0000-000000000103',
      '20000000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'Team A member linked a Team B contact to a Team A conversation';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.contact_tags (id, contact_id, tag_id)
    VALUES ('71000000-0000-0000-0000-000000000201', '30000000-0000-0000-0000-000000000102', '70000000-0000-0000-0000-000000000105');
    RAISE EXCEPTION 'Team A member linked a Team B tag to a Team A contact';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.messages (id, conversation_id, sender_type, sender_id, content_text)
    VALUES ('90000000-0000-0000-0000-000000000204', '40000000-0000-0000-0000-000000000104', 'agent', auth.uid(), 'forged browser send');
    RAISE EXCEPTION 'authenticated client inserted a message instead of using the guarded send path';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.team_members (team_id, user_id, role_in_team)
    VALUES ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000004', 'member');
    RAISE EXCEPTION 'ordinary member managed a team membership';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    PERFORM public.is_account_member(current_setting('phase2.test_account_id')::UUID);
    RAISE EXCEPTION 'legacy account membership RPC remained browser-callable';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    PERFORM public.redeem_invitation('not-a-real-token-hash');
    RAISE EXCEPTION 'legacy invitation redemption remained browser-callable';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    PERFORM * FROM public.match_ai_knowledge_fts(
      current_setting('phase2.test_account_id')::UUID, 'probe', 5
    );
    RAISE EXCEPTION 'authenticated role executed the service-only AI FTS RPC';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    PERFORM * FROM public.match_ai_knowledge_semantic(
      current_setting('phase2.test_account_id')::UUID, NULL::TEXT, 5
    );
    RAISE EXCEPTION 'authenticated role executed the service-only AI semantic RPC';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    PERFORM public.record_webhook_failure(
      'c1000000-0000-0000-0000-000000000102', 3
    );
    RAISE EXCEPTION 'authenticated role executed the service-only webhook failure RPC';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    PERFORM * FROM public.create_broadcast_with_recipients(
      current_setting('phase2.test_account_id')::UUID,
      auth.uid(), 'unauthorized probe', 'probe', 'en_US', 0,
      ARRAY[]::UUID[], '[]'::JSONB
    );
    RAISE EXCEPTION 'authenticated role executed the unscoped broadcast creator RPC';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    PERFORM public.merge_duplicate_contacts();
    RAISE EXCEPTION 'authenticated role executed the disabled contact-merge RPC';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.api_keys (account_id, created_by, name, key_prefix, key_hash)
    VALUES (current_setting('phase2.test_account_id')::UUID, auth.uid(), 'forged key', 'test', 'not-a-hash');
    RAISE EXCEPTION 'browser created an API key outside its guarded route';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.account_invitations (account_id, token_hash, role, expires_at)
    VALUES (current_setting('phase2.test_account_id')::UUID, 'phase2-invitation-probe', 'agent', now() + interval '1 hour');
    RAISE EXCEPTION 'browser inserted a legacy invitation';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  IF EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'flow-media' AND name = 'phase2-test/team-a/object.bin'
  ) THEN
    RAISE EXCEPTION 'authenticated user read a private media object';
  END IF;
  BEGIN
    INSERT INTO storage.objects (bucket_id, name)
    VALUES ('flow-media', 'phase2-test/team-a/forged.bin');
    RAISE EXCEPTION 'authenticated user wrote to the retired media bucket';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$$;
RESET ROLE;

-- Multi-team users see the union of their current memberships and can create
-- separate records in both, but cannot move an existing parent between teams.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000005', 'role', 'authenticated')::text,
  TRUE
);
DO $$
DECLARE
  v_account_id UUID := current_setting('phase2.multi_account_id')::UUID;
  v_rows INTEGER;
BEGIN
  IF NOT public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR NOT public.can_read_team('20000000-0000-0000-0000-000000000002')
     OR public.can_read_team('20000000-0000-0000-0000-000000000003')
     OR (SELECT count(*) FROM public.contacts
         WHERE id IN ('30000000-0000-0000-0000-000000000102', '30000000-0000-0000-0000-000000000103', '30000000-0000-0000-0000-000000000106')) <> 2 THEN
    RAISE EXCEPTION 'multi-team user did not see exactly the union of A and B';
  END IF;

  INSERT INTO public.contacts (id, user_id, account_id, phone, name, team_id)
  VALUES
    ('30000000-0000-0000-0000-000000000104', auth.uid(), v_account_id, '+8801999000104', 'Multi-team A contact', '20000000-0000-0000-0000-000000000001'),
    ('30000000-0000-0000-0000-000000000105', auth.uid(), v_account_id, '+8801999000105', 'Multi-team B contact', '20000000-0000-0000-0000-000000000002');
  IF (SELECT count(*) FROM public.contacts
      WHERE id IN ('30000000-0000-0000-0000-000000000104', '30000000-0000-0000-0000-000000000105')) <> 2 THEN
    RAISE EXCEPTION 'multi-team user could not create in both assigned teams';
  END IF;

  BEGIN
    UPDATE public.contacts SET team_id = '20000000-0000-0000-0000-000000000002'
    WHERE id = '30000000-0000-0000-0000-000000000104';
    RAISE EXCEPTION 'multi-team member moved a contact between teams';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  IF NOT public.phase2_can_read_presence(auth.uid())
     OR (SELECT count(*) FROM public.notifications
         WHERE id IN ('c0000000-0000-0000-0000-000000000102', 'c0000000-0000-0000-0000-000000000103', 'c0000000-0000-0000-0000-000000000104', 'c0000000-0000-0000-0000-000000000105')) <> 2 THEN
    RAISE EXCEPTION 'multi-team member did not see both assigned-team notifications/presence';
  END IF;
END;
$$;
RESET ROLE;

-- Membership removal is an authorized team-lead operation, not a privilege
-- ordinary members can invoke on themselves. Access changes on the next query.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000003', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  DELETE FROM public.team_members
  WHERE team_id = '20000000-0000-0000-0000-000000000002'
    AND user_id = '10000000-0000-0000-0000-000000000005';
  IF EXISTS (
    SELECT 1 FROM public.team_members
    WHERE team_id = '20000000-0000-0000-0000-000000000002'
      AND user_id = '10000000-0000-0000-0000-000000000005'
  ) THEN
    RAISE EXCEPTION 'team lead could not remove an ordinary Team B member';
  END IF;
END;
$$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000005', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF NOT public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR public.can_read_team('20000000-0000-0000-0000-000000000002')
     OR EXISTS (SELECT 1 FROM public.contacts WHERE id = '30000000-0000-0000-0000-000000000103')
     OR EXISTS (SELECT 1 FROM public.notifications WHERE id = 'c0000000-0000-0000-0000-000000000103') THEN
    RAISE EXCEPTION 'membership removal did not immediately revoke Team B access';
  END IF;
END;
$$;
RESET ROLE;

-- Viewer can read current Team A data but cannot write rows, memberships,
-- flow definitions, broadcasts, or direct messages.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000008', 'role', 'authenticated')::text,
  TRUE
);
DO $$
DECLARE
  v_rows INTEGER;
BEGIN
  IF NOT public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR public.can_work_team('20000000-0000-0000-0000-000000000001')
     OR (SELECT count(*) FROM public.contacts
         WHERE id IN ('30000000-0000-0000-0000-000000000102', '30000000-0000-0000-0000-000000000103')) <> 1 THEN
    RAISE EXCEPTION 'viewer did not receive read-only access to its team';
  END IF;
  UPDATE public.contacts SET name = 'viewer changed this'
  WHERE id = '30000000-0000-0000-0000-000000000102';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'viewer updated a contact'; END IF;
  DELETE FROM public.contacts WHERE id = '30000000-0000-0000-0000-000000000102';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'viewer deleted a contact'; END IF;
  BEGIN
    INSERT INTO public.contacts (id, user_id, account_id, phone, name, team_id)
    VALUES ('30000000-0000-0000-0000-000000000206', auth.uid(),
      (SELECT account_id FROM public.profiles WHERE user_id = auth.uid()),
      '+8801999000206', 'viewer insert', '20000000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'viewer inserted a contact';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    PERFORM public.replace_flow_nodes('b0000000-0000-0000-0000-000000000102', '[]'::JSONB);
    RAISE EXCEPTION 'viewer replaced a flow graph';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  BEGIN
    INSERT INTO public.team_members (team_id, user_id, role_in_team)
    VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004', 'member');
    RAISE EXCEPTION 'viewer managed team membership';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
  PERFORM public.touch_presence('online');
END;
$$;
RESET ROLE;

-- Team C has distinct records and a dedicated ordinary member, but no user in
-- A or B can see them. This also proves global role labels do not create team
-- access for non-super-admins.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000009', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF NOT public.can_read_team('20000000-0000-0000-0000-000000000003')
     OR public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR public.can_read_team('20000000-0000-0000-0000-000000000002')
     OR (SELECT count(*) FROM public.contacts
         WHERE id IN ('30000000-0000-0000-0000-000000000102', '30000000-0000-0000-0000-000000000103', '30000000-0000-0000-0000-000000000106')) <> 1
     OR NOT EXISTS (SELECT 1 FROM public.contacts WHERE id = '30000000-0000-0000-0000-000000000106') THEN
    RAISE EXCEPTION 'Team C member received access outside its sole team';
  END IF;
  IF (SELECT count(*) FROM public.team_members WHERE team_id = '20000000-0000-0000-0000-000000000003') <> 1
     OR EXISTS (SELECT 1 FROM public.profiles WHERE user_id = '10000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'Team C member saw another team roster or full profile';
  END IF;
END;
$$;
RESET ROLE;

-- Active global members with no current team membership receive no CRM rows or
-- dashboard aggregates; sharing a profile account never grants team access.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000010', 'role', 'authenticated')::text,
  TRUE
);
DO $$
DECLARE
  v_overview JSONB;
BEGIN
  IF NOT public.is_active_user()
     OR public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR public.can_read_team('20000000-0000-0000-0000-000000000002')
     OR public.can_read_team('20000000-0000-0000-0000-000000000003')
     OR EXISTS (SELECT 1 FROM public.contacts)
     OR EXISTS (SELECT 1 FROM public.conversations) THEN
    RAISE EXCEPTION 'active profile without membership received team CRM access';
  END IF;
  v_overview := public.dashboard_overview(30, 'UTC');
  IF v_overview->'attention'->>'waiting' <> '0'
     OR jsonb_array_length(v_overview->'pipeline'->'pipelines') <> 0
     OR (v_overview->'setup'->>'hasContacts')::BOOLEAN THEN
    RAISE EXCEPTION 'dashboard overview returned data without a current team';
  END IF;
END;
$$;
RESET ROLE;

-- An active super-admin is the only global team override. Full profiles and
-- presence remain private; team metadata/data and membership administration do
-- not require a membership row for the super-admin.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000002', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF NOT public.is_super_admin()
     OR NOT public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR NOT public.can_read_team('20000000-0000-0000-0000-000000000002')
     OR NOT public.can_read_team('20000000-0000-0000-0000-000000000003')
     OR NOT public.can_work_team('20000000-0000-0000-0000-000000000003')
     OR (SELECT count(*) FROM public.contacts
         WHERE id IN ('30000000-0000-0000-0000-000000000102', '30000000-0000-0000-0000-000000000103', '30000000-0000-0000-0000-000000000106')) <> 3 THEN
    RAISE EXCEPTION 'active super-admin did not receive explicit global team access';
  END IF;
  IF EXISTS (SELECT 1 FROM public.profiles WHERE user_id = '10000000-0000-0000-0000-000000000001')
     OR public.phase2_can_read_presence('10000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'super-admin bypassed private profiles or shared-team presence';
  END IF;

  INSERT INTO public.team_members (team_id, user_id, role_in_team)
  VALUES ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000004', 'team_lead');
  IF NOT EXISTS (
    SELECT 1 FROM public.team_members
    WHERE team_id = '20000000-0000-0000-0000-000000000003'
      AND user_id = '10000000-0000-0000-0000-000000000004'
      AND role_in_team = 'team_lead'
  ) THEN
    RAISE EXCEPTION 'super-admin could not assign a team lead globally';
  END IF;
  DELETE FROM public.team_members
  WHERE team_id = '20000000-0000-0000-0000-000000000003'
    AND user_id = '10000000-0000-0000-0000-000000000004';
END;
$$;
RESET ROLE;

-- Deactivation immediately removes the current team union; reactivation restores
-- only the still-assigned team. A forced-password profile remains denied too.
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000006', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF public.is_active_user()
     OR public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR EXISTS (SELECT 1 FROM public.contacts WHERE id = '30000000-0000-0000-0000-000000000102')
     OR public.phase2_can_read_presence(auth.uid()) THEN
    RAISE EXCEPTION 'deactivated member retained team, CRM, or presence access';
  END IF;
  BEGIN
    PERFORM public.touch_presence('online');
    RAISE EXCEPTION 'deactivated member touched presence';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$$;
RESET ROLE;
UPDATE public.profiles SET is_active = TRUE
WHERE user_id = '10000000-0000-0000-0000-000000000006';
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000006', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF NOT public.is_active_user()
     OR NOT public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR NOT EXISTS (SELECT 1 FROM public.contacts WHERE id = '30000000-0000-0000-0000-000000000102') THEN
    RAISE EXCEPTION 'reactivated member did not regain only still-assigned Team A access';
  END IF;
END;
$$;
RESET ROLE;
UPDATE public.profiles SET is_active = FALSE
WHERE user_id = '10000000-0000-0000-0000-000000000006';
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000007', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF public.is_active_user()
     OR public.can_read_team('20000000-0000-0000-0000-000000000001')
     OR EXISTS (SELECT 1 FROM public.contacts WHERE id = '30000000-0000-0000-0000-000000000102')
     OR public.phase2_can_read_presence(auth.uid()) THEN
    RAISE EXCEPTION 'password-gated member retained team, CRM, or presence access';
  END IF;
END;
$$;
RESET ROLE;

-- ============================================================
-- Google sign-in + roster provisioning (migration 067)
-- ============================================================
-- Synthetic provisions for Google-signup fixtures.
INSERT INTO public.carrybee_user_provisions
  (email, full_name, designation, carrybee_role, epid)
VALUES
  ('behavior-google-lead@carrybee.com', 'Behavior Google Lead', 'Team Lead', 'team_lead', 'CL-90001'),
  ('behavior-google-member@carrybee.com', 'Behavior Google Member', 'Member', 'member', NULL),
  ('behavior-google-unverified@carrybee.com', 'Behavior Google Unverified', 'Member', 'member', NULL),
  ('behavior-invited@carrybee.com', 'Behavior Invited Legacy', 'Member', 'member', NULL);

-- Roster intentions written by a roster apply: Team A as team_lead and
-- Team B as member, applied when the person first signs in with Google.
INSERT INTO public.carrybee_provision_teams (provision_email, team_id, role_in_team)
VALUES
  ('behavior-google-lead@carrybee.com', '20000000-0000-0000-0000-000000000001', 'team_lead'),
  ('behavior-google-lead@carrybee.com', '20000000-0000-0000-0000-000000000002', 'member');

-- Browser roles cannot read or write the new roster tables (no grants
-- fail closed; the phase2_browser_deny policies are asserted in
-- verify-schema.sql).
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000001', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  BEGIN
    PERFORM 1 FROM public.carrybee_provision_teams;
    RAISE EXCEPTION 'authenticated role read the provision team table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    INSERT INTO public.carrybee_provision_teams (provision_email, team_id, role_in_team)
    VALUES ('behavior-member@carrybee.com', '20000000-0000-0000-0000-000000000001', 'member');
    RAISE EXCEPTION 'authenticated role inserted into the provision team table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM 1 FROM public.carrybee_audit_log;
    RAISE EXCEPTION 'authenticated role read the roster audit log';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$$;
RESET ROLE;
-- The probes above leave request.jwt.claims set for the rest of the
-- transaction; clear it so phase2_guard_team_member_write sees a
-- non-browser role (as it would for these privileged fixture inserts).
SELECT set_config('request.jwt.claims', '{"role":"anon"}', TRUE);

DO $$
BEGIN
  -- 1. Verified, provisioned Google signup: profile with the provision's
  --    role/epid/designation (client metadata is poisoned to prove it is
  --    ignored), no password gate, and both provision team memberships.
  INSERT INTO auth.users
    (id, instance_id, aud, role, email, encrypted_password,
     email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
     created_at, updated_at)
  VALUES
    ('10000000-0000-0000-0000-000000000021', '00000000-0000-0000-0000-000000000000',
     'authenticated', 'authenticated',
     'behavior-google-lead@carrybee.com', '', now(),
     '{"provider":"google","providers":["google"]}',
     '{"email":"behavior-google-lead@carrybee.com","email_verified":true,"hd":"carrybee.com","full_name":"Client Supplied Name","carrybee_role":"super_admin","role":"super_admin"}',
     now(), now());

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = '10000000-0000-0000-0000-000000000021'
      AND email = 'behavior-google-lead@carrybee.com'
      AND full_name = 'Behavior Google Lead'
      AND carrybee_role = 'team_lead'
      AND epid = 'CL-90001'
      AND designation = 'Team Lead'
      AND NOT force_password_change
      AND is_active
  ) THEN
    RAISE EXCEPTION 'verified Google signup did not create the provisioned profile without a password gate';
  END IF;

  IF (SELECT count(*) FROM public.team_members
       WHERE user_id = '10000000-0000-0000-0000-000000000021') <> 2
     OR NOT EXISTS (
       SELECT 1 FROM public.team_members
       WHERE user_id = '10000000-0000-0000-0000-000000000021'
         AND team_id = '20000000-0000-0000-0000-000000000001'
         AND role_in_team = 'team_lead')
     OR NOT EXISTS (
       SELECT 1 FROM public.team_members
       WHERE user_id = '10000000-0000-0000-0000-000000000021'
         AND team_id = '20000000-0000-0000-0000-000000000002'
         AND role_in_team = 'member') THEN
    RAISE EXCEPTION 'verified Google signup did not apply provision team memberships';
  END IF;

  -- 2. Unprovisioned @carrybee.com Google signup rejected.
  BEGIN
    INSERT INTO auth.users
      (id, instance_id, aud, role, email, encrypted_password,
       email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
       created_at, updated_at)
    VALUES
      ('10000000-0000-0000-0000-000000000022', '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated',
       'behavior-google-stranger@carrybee.com', '', now(),
       '{"provider":"google","providers":["google"]}',
       '{"email":"behavior-google-stranger@carrybee.com","email_verified":true}',
       now(), now());
    RAISE EXCEPTION 'unprovisioned Google signup unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  -- 3. Non-carrybee Google signup rejected.
  BEGIN
    INSERT INTO auth.users
      (id, instance_id, aud, role, email, encrypted_password,
       email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
       created_at, updated_at)
    VALUES
      ('10000000-0000-0000-0000-000000000023', '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated',
       'behavior-outsider@gmail.com', '', now(),
       '{"provider":"google","providers":["google"]}',
       '{"email":"behavior-outsider@gmail.com","email_verified":true}',
       now(), now());
    RAISE EXCEPTION 'non-CarryBee Google signup unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  -- 4. Unverified Google signup rejected (provisioned email, verified=false).
  BEGIN
    INSERT INTO auth.users
      (id, instance_id, aud, role, email, encrypted_password,
       email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
       created_at, updated_at)
    VALUES
      ('10000000-0000-0000-0000-000000000024', '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated',
       'behavior-google-unverified@carrybee.com', '', NULL,
       '{"provider":"google","providers":["google"]}',
       '{"email":"behavior-google-unverified@carrybee.com","email_verified":false}',
       now(), now());
    RAISE EXCEPTION 'unverified Google signup unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  -- 5. The legacy invite/password path keeps the forced password gate.
  INSERT INTO auth.users
    (id, instance_id, aud, role, email, encrypted_password,
     email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
     created_at, updated_at)
  VALUES
    ('10000000-0000-0000-0000-000000000022', '00000000-0000-0000-0000-000000000000',
     'authenticated', 'authenticated',
     'behavior-invited@carrybee.com', '', now(),
     '{"provider":"email","providers":["email"]}', '{}', now(), now());

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = '10000000-0000-0000-0000-000000000022'
      AND force_password_change
  ) THEN
    RAISE EXCEPTION 'email invite path lost the forced password gate';
  END IF;

  -- 6. email-then-Google linking: one profile, and the verified Google
  --    identity clears the change-password gate (proxy must not redirect
  --    Google users to /change-password).
  UPDATE public.profiles
  SET force_password_change = TRUE
  WHERE user_id = '10000000-0000-0000-0000-000000000001';

  INSERT INTO auth.identities (provider_id, user_id, provider, identity_data)
  VALUES (
    'google-oauth2|behavior-member-link',
    '10000000-0000-0000-0000-000000000001',
    'google',
    '{"sub":"behavior-member-link","email":"behavior-member@carrybee.com","email_verified":true}'
  );

  IF (SELECT count(*) FROM public.profiles
       WHERE email = 'behavior-member@carrybee.com') <> 1 THEN
    RAISE EXCEPTION 'email-then-Google linking created a second profile';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = '10000000-0000-0000-0000-000000000001'
      AND force_password_change
  ) THEN
    RAISE EXCEPTION 'verified Google identity did not clear the change-password gate';
  END IF;

  -- 7. An unverified Google identity link is rejected.
  BEGIN
    INSERT INTO auth.identities (provider_id, user_id, provider, identity_data)
    VALUES (
      'google-oauth2|behavior-bad-link',
      '10000000-0000-0000-0000-000000000002',
      'google',
      '{"sub":"behavior-bad-link","email":"behavior-super@carrybee.com","email_verified":false}'
    );
    RAISE EXCEPTION 'unverified Google identity link unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  -- 8. A Google identity for someone no longer provisioned is rejected.
  DELETE FROM public.carrybee_user_provisions
  WHERE email = 'behavior-invited@carrybee.com';
  BEGIN
    INSERT INTO auth.identities (provider_id, user_id, provider, identity_data)
    VALUES (
      'google-oauth2|behavior-unprovisioned-link',
      '10000000-0000-0000-0000-000000000022',
      'google',
      '{"sub":"behavior-unprovisioned-link","email":"behavior-invited@carrybee.com","email_verified":true}'
    );
    RAISE EXCEPTION 'unprovisioned Google identity link unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  -- 9. Password self-signup for a provisioned address is rejected, so
  --     Supabase disable_signup=false (needed for Google's first-login
  --     user creation) never opens a password backdoor.
  BEGIN
    INSERT INTO auth.users
      (id, instance_id, aud, role, email, encrypted_password,
       email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
       created_at, updated_at)
    VALUES
      ('10000000-0000-0000-0000-000000000025', '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated',
       'behavior-google-member@carrybee.com',
       '$2a$10$92IXUNpkjO0rOQ5byMi.Ye4oKoEa3Ro9llC/.og/at2uheWG/igi.',
       now(),
       '{"provider":"email","providers":["email"]}', '{}', now(), now());
    RAISE EXCEPTION 'password self-signup unexpectedly succeeded';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END;
$$;

-- The Google user passes the proxy gate (no /change-password redirect).
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  json_build_object('sub', '10000000-0000-0000-0000-000000000021', 'role', 'authenticated')::text,
  TRUE
);
DO $$
BEGIN
  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'Google user (no password) is still gated — proxy would redirect to /change-password';
  END IF;
END;
$$;
RESET ROLE;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', TRUE);

-- 10. Two-team lead: a second roster apply keeps both memberships.
DO $$
DECLARE
  v_payload JSONB;
  v_count INTEGER;
BEGIN
  -- Keep every membership of people NOT on the sheet (listed-not-touched).
  SELECT COALESCE(
    jsonb_agg(jsonb_build_object(
      'team_id', tm.team_id,
      'user_id', tm.user_id,
      'role_in_team', tm.role_in_team
    )),
    '[]'::jsonb
  )
  INTO v_payload
  FROM public.team_members AS tm
  WHERE tm.user_id <> '10000000-0000-0000-0000-000000000021';

  -- The sheet's intent for the Google lead: both teams.
  v_payload := v_payload || '[
    {"team_id":"20000000-0000-0000-0000-000000000001","user_id":"10000000-0000-0000-0000-000000000021","role_in_team":"team_lead"},
    {"team_id":"20000000-0000-0000-0000-000000000002","user_id":"10000000-0000-0000-0000-000000000021","role_in_team":"member"}
  ]'::jsonb;

  -- Apply once, then apply the same roster again.
  PERFORM public.carrybee_sync_memberships(v_payload, TRUE);
  PERFORM public.carrybee_sync_memberships(v_payload, TRUE);

  SELECT count(*) INTO v_count
  FROM public.team_members
  WHERE user_id = '10000000-0000-0000-0000-000000000021';
  IF v_count <> 2 THEN
    RAISE EXCEPTION 'two-team lead did not keep both memberships after re-apply (got %)', v_count;
  END IF;
  IF NOT EXISTS (
       SELECT 1 FROM public.team_members
       WHERE user_id = '10000000-0000-0000-0000-000000000021'
         AND team_id = '20000000-0000-0000-0000-000000000001'
         AND role_in_team = 'team_lead')
     OR NOT EXISTS (
       SELECT 1 FROM public.team_members
       WHERE user_id = '10000000-0000-0000-0000-000000000021'
         AND team_id = '20000000-0000-0000-0000-000000000002'
         AND role_in_team = 'member') THEN
    RAISE EXCEPTION 'two-team lead lost a membership role after re-apply';
  END IF;
END;
$$;

ROLLBACK;
