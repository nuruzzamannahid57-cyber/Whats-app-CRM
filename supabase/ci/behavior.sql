-- Behavioral regression tests for CarryBee controls. This file runs after a
-- clean local reset and rolls back every fixture on success.
BEGIN;

-- This suite targets RLS and trigger behavior, not the separate table-ACL
-- contract. Grant the minimum legacy profile/account privileges needed by the
-- authenticated probes; the transaction rollback restores the original ACLs.
GRANT SELECT ON public.accounts TO authenticated;
GRANT SELECT, UPDATE ON public.profiles TO authenticated;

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
  ('behavior-member-b@carrybee.com', 'Behavior Member B', 'Tester', 'member');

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
   'behavior-member-b@carrybee.com', '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now());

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
  '10000000-0000-0000-0000-000000000004'
);

INSERT INTO public.team_members (team_id, user_id, role_in_team)
VALUES
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003', 'team_lead'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000003', 'team_lead');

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
  IF public.is_account_member(current_setting('phase2.test_account_id')::UUID) THEN
    RAISE EXCEPTION 'first-login user passed account membership before password change';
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
  IF NOT public.is_account_member(current_setting('phase2.test_account_id')::UUID) THEN
    RAISE EXCEPTION 'password-changed user did not regain account membership';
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

INSERT INTO public.team_members (team_id, user_id, role_in_team)
VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'member');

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

ROLLBACK;
