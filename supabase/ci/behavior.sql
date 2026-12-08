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

ROLLBACK;
