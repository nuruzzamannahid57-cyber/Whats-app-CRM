-- Behavioral regression tests for CarryBee database controls. Run only after a
-- clean local reset; this transaction rolls every fixture back on success.
BEGIN;

DO $$
DECLARE
  v_member UUID := gen_random_uuid();
  v_super_admin UUID := gen_random_uuid();
  v_team_a UUID := gen_random_uuid();
  v_team_b UUID := gen_random_uuid();
  v_member_email TEXT := gen_random_uuid()::text || '@carrybee.com';
  v_admin_email TEXT := gen_random_uuid()::text || '@carrybee.com';
  v_member_account UUID;
  v_admin_account UUID;
  v_account_role public.account_role_enum;
  v_blocked BOOLEAN := FALSE;
BEGIN
  INSERT INTO public.carrybee_user_provisions
    (email, full_name, designation, carrybee_role)
  VALUES
    (v_member_email, 'Behavior Test Member', 'Tester', 'member'),
    (v_admin_email, 'Behavior Test Super Admin', 'Tester', 'super_admin');

  INSERT INTO auth.users
    (id, instance_id, aud, role, email, encrypted_password,
     email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
     created_at, updated_at)
  VALUES
    (v_member, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
     v_member_email, '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
    (v_super_admin, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
     v_admin_email, '', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now());

  SELECT account_id INTO STRICT v_member_account
  FROM public.profiles WHERE user_id = v_member;
  SELECT account_id INTO STRICT v_admin_account
  FROM public.profiles WHERE user_id = v_super_admin;

  -- CarryBee role is authoritative and mapped into the legacy enum.
  UPDATE public.profiles SET carrybee_role = 'team_lead' WHERE user_id = v_member;
  SELECT account_role INTO STRICT v_account_role
  FROM public.profiles WHERE user_id = v_member;
  IF v_account_role <> 'admin'::public.account_role_enum THEN
    RAISE EXCEPTION 'team_lead did not derive legacy admin account role';
  END IF;
  UPDATE public.profiles SET carrybee_role = 'member' WHERE user_id = v_member;

  -- SECURITY DEFINER invitation redemption cannot move a CarryBee member.
  BEGIN
    UPDATE public.profiles SET account_id = v_admin_account WHERE user_id = v_member;
  EXCEPTION WHEN insufficient_privilege THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'legacy account move unexpectedly succeeded for a member';
  END IF;

  -- A roster membership sync is additive unless pruning is explicitly set.
  INSERT INTO public.teams (id, name, slug)
  VALUES (v_team_a, 'Behavior test A ' || v_team_a, 'behavior-a-' || v_team_a),
         (v_team_b, 'Behavior test B ' || v_team_b, 'behavior-b-' || v_team_b);
  INSERT INTO public.team_members (team_id, user_id, role_in_team)
  VALUES (v_team_b, v_member, 'member');

  PERFORM public.carrybee_sync_memberships(
    jsonb_build_array(jsonb_build_object(
      'team_id', v_team_a, 'user_id', v_member, 'role_in_team', 'member'
    )),
    FALSE
  );
  IF NOT EXISTS (SELECT 1 FROM public.team_members WHERE team_id = v_team_a AND user_id = v_member)
     OR NOT EXISTS (SELECT 1 FROM public.team_members WHERE team_id = v_team_b AND user_id = v_member) THEN
    RAISE EXCEPTION 'default membership sync was not additive';
  END IF;

  PERFORM public.carrybee_sync_memberships(
    jsonb_build_array(jsonb_build_object(
      'team_id', v_team_a, 'user_id', v_member, 'role_in_team', 'member'
    )),
    TRUE
  );
  IF NOT EXISTS (SELECT 1 FROM public.team_members WHERE team_id = v_team_a AND user_id = v_member)
     OR EXISTS (SELECT 1 FROM public.team_members WHERE team_id = v_team_b AND user_id = v_member) THEN
    RAISE EXCEPTION 'explicit prune did not retain only requested membership';
  END IF;

  -- Bengali is not accepted before a complete catalogue is shipped.
  v_blocked := FALSE;
  BEGIN
    UPDATE public.profiles SET preferred_locale = 'bn' WHERE user_id = v_member;
  EXCEPTION WHEN check_violation THEN
    v_blocked := TRUE;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'unsupported Bengali profile locale unexpectedly succeeded';
  END IF;

  -- Super admins remain eligible for the inherited account invitation flow.
  UPDATE public.profiles SET account_id = v_member_account WHERE user_id = v_super_admin;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE user_id = v_super_admin AND account_id = v_member_account
      AND carrybee_role = 'super_admin' AND account_role = 'owner'
  ) THEN
    RAISE EXCEPTION 'super-admin account move or role mapping did not persist';
  END IF;
END;
$$;

ROLLBACK;
