-- CarryBee Express Ltd. internal-CRM foundation.
-- Reversible: the rollback block at the end removes only objects/columns
-- introduced here. Apply with `supabase db push` after reviewing the SQL.

ALTER TABLE public.accounts
  ADD COLUMN IF NOT EXISTS default_timezone TEXT NOT NULL DEFAULT 'Asia/Dhaka';
COMMENT ON COLUMN public.accounts.default_timezone IS 'Business timezone for date filters, reminders, and reporting.';

-- The SQL-language helper below is validated when created, so its profile
-- gate columns must exist before the function body is defined.
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS force_password_change BOOLEAN NOT NULL DEFAULT FALSE;

-- Existing wacrm tables already use this helper in their RLS policies.
-- Also gate inactive and first-login accounts at the database boundary,
-- so direct PostgREST calls cannot skip the app's proxy redirects.
CREATE OR REPLACE FUNCTION public.is_account_member(
  target_account_id UUID,
  min_role public.account_role_enum DEFAULT 'viewer'
) RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.user_id = auth.uid()
      AND p.account_id = target_account_id
      AND p.is_active
      AND NOT p.force_password_change
      AND CASE p.account_role
            WHEN 'owner' THEN 4
            WHEN 'admin' THEN 3
            WHEN 'agent' THEN 2
            WHEN 'viewer' THEN 1
          END >= CASE min_role
            WHEN 'owner' THEN 4
            WHEN 'admin' THEN 3
            WHEN 'agent' THEN 2
            WHEN 'viewer' THEN 1
          END
  );
$$;
ALTER FUNCTION public.is_account_member(UUID, public.account_role_enum) OWNER TO postgres;
GRANT EXECUTE ON FUNCTION public.is_account_member(UUID, public.account_role_enum) TO authenticated, service_role;

CREATE TABLE IF NOT EXISTS public.teams (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL UNIQUE,
  slug TEXT NOT NULL UNIQUE,
  share_merchants_with_team BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'team_member_role') THEN
    CREATE TYPE public.team_member_role AS ENUM ('team_lead', 'member');
  END IF;
END;
$$;

CREATE TABLE IF NOT EXISTS public.team_members (
  team_id UUID NOT NULL REFERENCES public.teams(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role_in_team public.team_member_role NOT NULL DEFAULT 'member',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (team_id, user_id)
);

-- One RPC call is one database transaction: roster membership writes are
-- atomic, additive by default, and only prune when an operator opts in.
CREATE OR REPLACE FUNCTION public.carrybee_sync_memberships(
  p_memberships JSONB,
  p_prune BOOLEAN DEFAULT FALSE
) RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rows INTEGER := 0;
BEGIN
  IF jsonb_typeof(p_memberships) <> 'array' THEN
    RAISE EXCEPTION 'Membership payload must be a JSON array'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  IF p_prune THEN
    DELETE FROM public.team_members tm
    WHERE NOT EXISTS (
      SELECT 1
      FROM jsonb_to_recordset(p_memberships) AS desired(
        team_id UUID,
        user_id UUID,
        role_in_team public.team_member_role
      )
      WHERE desired.team_id = tm.team_id
        AND desired.user_id = tm.user_id
    );
    GET DIAGNOSTICS v_rows = ROW_COUNT;
  END IF;

  INSERT INTO public.team_members (team_id, user_id, role_in_team)
  SELECT desired.team_id, desired.user_id, desired.role_in_team
  FROM jsonb_to_recordset(p_memberships) AS desired(
    team_id UUID,
    user_id UUID,
    role_in_team public.team_member_role
  )
  ON CONFLICT (team_id, user_id) DO UPDATE
    SET role_in_team = EXCLUDED.role_in_team;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END;
$$;
ALTER FUNCTION public.carrybee_sync_memberships(JSONB, BOOLEAN) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.carrybee_sync_memberships(JSONB, BOOLEAN) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.carrybee_sync_memberships(JSONB, BOOLEAN) TO service_role;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS epid TEXT,
  ADD COLUMN IF NOT EXISTS designation TEXT,
  ADD COLUMN IF NOT EXISTS carrybee_role TEXT NOT NULL DEFAULT 'member',
  ADD COLUMN IF NOT EXISTS preferred_locale TEXT NOT NULL DEFAULT 'en';

ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS profiles_carrybee_role_check,
  ADD CONSTRAINT profiles_carrybee_role_check
    CHECK (carrybee_role IN ('super_admin', 'team_lead', 'member', 'viewer')),
  DROP CONSTRAINT IF EXISTS profiles_preferred_locale_check,
  ADD CONSTRAINT profiles_preferred_locale_check
    CHECK (preferred_locale IN ('en', 'bn', 'ko', 'pt', 'es'));

CREATE UNIQUE INDEX IF NOT EXISTS profiles_epid_unique_when_present
  ON public.profiles (epid) WHERE epid IS NOT NULL;
CREATE INDEX IF NOT EXISTS team_members_user_role_idx
  ON public.team_members (user_id, role_in_team);

-- CarryBee roles are canonical; the inherited account role is derived for
-- compatibility with legacy wacrm authorization checks.
CREATE OR REPLACE FUNCTION public.sync_carrybee_account_role()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  NEW.account_role := CASE NEW.carrybee_role
    WHEN 'super_admin' THEN 'owner'::public.account_role_enum
    WHEN 'team_lead' THEN 'admin'::public.account_role_enum
    WHEN 'member' THEN 'agent'::public.account_role_enum
    WHEN 'viewer' THEN 'viewer'::public.account_role_enum
    ELSE 'agent'::public.account_role_enum
  END;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.sync_carrybee_account_role() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.sync_carrybee_account_role() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS carrybee_profile_role_sync ON public.profiles;
DROP TRIGGER IF EXISTS zz_carrybee_profile_role_sync ON public.profiles;
CREATE TRIGGER zz_carrybee_profile_role_sync
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.sync_carrybee_account_role();

-- Reconcile existing rows too. The new CarryBee role column defaults legacy
-- profiles to member until the trusted roster assigns their canonical role.
UPDATE public.profiles
SET account_role = CASE carrybee_role
  WHEN 'super_admin' THEN 'owner'::public.account_role_enum
  WHEN 'team_lead' THEN 'admin'::public.account_role_enum
  WHEN 'member' THEN 'agent'::public.account_role_enum
  WHEN 'viewer' THEN 'viewer'::public.account_role_enum
  ELSE 'agent'::public.account_role_enum
END
WHERE account_role IS DISTINCT FROM CASE carrybee_role
  WHEN 'super_admin' THEN 'owner'::public.account_role_enum
  WHEN 'team_lead' THEN 'admin'::public.account_role_enum
  WHEN 'member' THEN 'agent'::public.account_role_enum
  WHEN 'viewer' THEN 'viewer'::public.account_role_enum
  ELSE 'agent'::public.account_role_enum
END;

-- Used only by the server-side seed/admin workflow. There is intentionally
-- no client policy or authenticated grant on this pre-provisioning table.
CREATE TABLE IF NOT EXISTS public.carrybee_user_provisions (
  email TEXT PRIMARY KEY,
  full_name TEXT NOT NULL,
  epid TEXT,
  designation TEXT NOT NULL,
  carrybee_role TEXT NOT NULL CHECK (carrybee_role IN ('super_admin', 'team_lead', 'member', 'viewer')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT carrybee_provision_email_domain CHECK (email = lower(btrim(email)) AND email ~ '^[^@[:space:]]+@carrybee\.com$')
);
CREATE UNIQUE INDEX IF NOT EXISTS carrybee_provisions_epid_unique_when_present
  ON public.carrybee_user_provisions(epid) WHERE epid IS NOT NULL;
ALTER TABLE public.carrybee_user_provisions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.carrybee_user_provisions FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.carrybee_user_provisions TO service_role;

-- Existing legacy profiles intentionally remain active on migration apply.
-- Operators may run the explicit --lockdown-unprovisioned seeder mode after
-- loading and reviewing the roster; see docs/deploy-carrybee.md.

ALTER TABLE public.teams ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.team_members ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.teams, public.team_members TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.carrybee_is_super_admin(p_user_id UUID DEFAULT auth.uid())
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = p_user_id
      AND p.carrybee_role = 'super_admin'
      AND p.is_active
      AND NOT p.force_password_change
  );
$$;
ALTER FUNCTION public.carrybee_is_super_admin(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.carrybee_is_super_admin(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.carrybee_is_super_admin(UUID) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.carrybee_is_team_lead(p_team_id UUID, p_user_id UUID DEFAULT auth.uid())
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.team_members tm
    JOIN public.profiles p ON p.user_id = tm.user_id
    WHERE tm.team_id = p_team_id
      AND tm.user_id = p_user_id
      AND tm.role_in_team = 'team_lead'
      AND p.is_active
      AND NOT p.force_password_change
  );
$$;
ALTER FUNCTION public.carrybee_is_team_lead(UUID, UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.carrybee_is_team_lead(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.carrybee_is_team_lead(UUID, UUID) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.carrybee_can_be_team_member(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.user_id = p_user_id
      AND p.is_active
      AND NOT p.force_password_change
      AND p.carrybee_role <> 'super_admin'
  );
$$;
ALTER FUNCTION public.carrybee_can_be_team_member(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.carrybee_can_be_team_member(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.carrybee_can_be_team_member(UUID) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.carrybee_is_team_member(p_team_id UUID, p_user_id UUID DEFAULT auth.uid())
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.team_members tm
    JOIN public.profiles p ON p.user_id = tm.user_id
    WHERE tm.team_id = p_team_id
      AND tm.user_id = p_user_id
      AND p.is_active
      AND NOT p.force_password_change
  );
$$;
ALTER FUNCTION public.carrybee_is_team_member(UUID, UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.carrybee_is_team_member(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.carrybee_is_team_member(UUID, UUID) TO authenticated, service_role;

DROP POLICY IF EXISTS carrybee_teams_read ON public.teams;
CREATE POLICY carrybee_teams_read ON public.teams FOR SELECT TO authenticated
  USING (public.carrybee_is_super_admin() OR public.carrybee_is_team_member(id));
DROP POLICY IF EXISTS carrybee_teams_admin_write ON public.teams;
CREATE POLICY carrybee_teams_admin_write ON public.teams FOR ALL TO authenticated
  USING (public.carrybee_is_super_admin())
  WITH CHECK (public.carrybee_is_super_admin());

DROP POLICY IF EXISTS carrybee_team_members_read ON public.team_members;
CREATE POLICY carrybee_team_members_read ON public.team_members FOR SELECT TO authenticated
  USING (
    public.carrybee_is_super_admin()
    OR user_id = auth.uid()
    OR public.carrybee_is_team_lead(team_id)
  );
DROP POLICY IF EXISTS carrybee_team_members_insert ON public.team_members;
CREATE POLICY carrybee_team_members_insert ON public.team_members FOR INSERT TO authenticated
  WITH CHECK (
    public.carrybee_is_super_admin()
    OR (
      public.carrybee_is_team_lead(team_id)
      AND role_in_team = 'member'
      AND public.carrybee_can_be_team_member(user_id)
    )
  );
DROP POLICY IF EXISTS carrybee_team_members_update ON public.team_members;
CREATE POLICY carrybee_team_members_update ON public.team_members FOR UPDATE TO authenticated
  USING (
    public.carrybee_is_super_admin()
    OR (public.carrybee_is_team_lead(team_id) AND role_in_team = 'member')
  )
  WITH CHECK (
    public.carrybee_is_super_admin()
    OR (
      public.carrybee_is_team_lead(team_id)
      AND role_in_team = 'member'
      AND public.carrybee_can_be_team_member(user_id)
    )
  );
DROP POLICY IF EXISTS carrybee_team_members_delete ON public.team_members;
CREATE POLICY carrybee_team_members_delete ON public.team_members FOR DELETE TO authenticated
  USING (
    public.carrybee_is_super_admin()
    OR (public.carrybee_is_team_lead(team_id) AND role_in_team = 'member')
  );

-- Self-service profile edits cannot grant a privileged CRM role, reactivate a
-- disabled account, or clear the mandatory first-login password gate.
CREATE OR REPLACE FUNCTION public.enforce_profile_privilege_columns()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user <> 'authenticated' THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION 'profiles are created by the auth trigger or admin workflow'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.account_role IS DISTINCT FROM OLD.account_role
     OR NEW.account_id IS DISTINCT FROM OLD.account_id
     OR NEW.carrybee_role IS DISTINCT FROM OLD.carrybee_role
     OR NEW.is_active IS DISTINCT FROM OLD.is_active
     OR NEW.force_password_change IS DISTINCT FROM OLD.force_password_change
     OR NEW.epid IS DISTINCT FROM OLD.epid
     OR lower(NEW.email) IS DISTINCT FROM lower(OLD.email)
  THEN
    RAISE EXCEPTION 'privileged profile fields are admin-managed'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.enforce_profile_privilege_columns() OWNER TO postgres;

-- Auth email changes stay within the provisioned corporate domain too.
CREATE OR REPLACE FUNCTION public.enforce_carrybee_auth_email()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.email IS NULL OR lower(NEW.email) !~ '^[^@[:space:]]+@carrybee\.com$' THEN
    RAISE EXCEPTION 'Only @carrybee.com accounts are permitted' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.carrybee_user_provisions p
    WHERE p.email = lower(btrim(NEW.email))
  ) THEN
    RAISE EXCEPTION 'This email has not been pre-provisioned by CarryBee IT' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE public.profiles SET email = lower(NEW.email) WHERE user_id = NEW.id;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.enforce_carrybee_auth_email() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.enforce_carrybee_auth_email() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS carrybee_auth_email_guard ON auth.users;
CREATE TRIGGER carrybee_auth_email_guard
  BEFORE UPDATE OF email ON auth.users
  FOR EACH ROW
  WHEN (OLD.email IS DISTINCT FROM NEW.email)
  EXECUTE FUNCTION public.enforce_carrybee_auth_email();

-- Only an actual Supabase Auth password-hash change clears the mandatory
-- password flag. User metadata/profile updates cannot unlock protected RLS.
CREATE OR REPLACE FUNCTION public.clear_carrybee_first_password_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.encrypted_password IS DISTINCT FROM OLD.encrypted_password THEN
    UPDATE public.profiles
    SET force_password_change = FALSE
    WHERE user_id = NEW.id
      AND is_active
      AND force_password_change;
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.clear_carrybee_first_password_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.clear_carrybee_first_password_change() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS carrybee_first_password_change ON auth.users;
CREATE TRIGGER carrybee_first_password_change
  AFTER UPDATE OF encrypted_password ON auth.users
  FOR EACH ROW
  WHEN (OLD.encrypted_password IS DISTINCT FROM NEW.encrypted_password)
  EXECUTE FUNCTION public.clear_carrybee_first_password_change();

-- Auth users can only be created for an email pre-loaded by the trusted seed
-- script. Supabase Auth's public sign-up switch must also be disabled; this
-- trigger is a database-side defense against accidental provider exposure.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_name TEXT;
  v_account UUID;
  v_provision public.carrybee_user_provisions%ROWTYPE;
  v_account_role public.account_role_enum;
BEGIN
  IF NEW.email IS NULL OR lower(NEW.email) !~ '^[^@[:space:]]+@carrybee\.com$' THEN
    RAISE EXCEPTION 'Only @carrybee.com accounts are permitted' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_provision
  FROM public.carrybee_user_provisions
  WHERE email = lower(btrim(NEW.email));
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This email has not been pre-provisioned by CarryBee IT' USING ERRCODE = 'check_violation';
  END IF;

  v_name := COALESCE(NULLIF(v_provision.full_name, ''), NEW.raw_user_meta_data->>'full_name', '');
  v_account_role := CASE v_provision.carrybee_role
    WHEN 'super_admin' THEN 'owner'::public.account_role_enum
    WHEN 'team_lead' THEN 'admin'::public.account_role_enum
    WHEN 'viewer' THEN 'viewer'::public.account_role_enum
    ELSE 'agent'::public.account_role_enum
  END;

  INSERT INTO public.accounts (name, owner_user_id)
  VALUES (COALESCE(NULLIF(v_name, ''), NEW.email), NEW.id)
  RETURNING id INTO v_account;

  INSERT INTO public.profiles (
    user_id, full_name, email, account_id, account_role,
    epid, designation, carrybee_role, force_password_change
  ) VALUES (
    NEW.id, v_name, lower(NEW.email), v_account, v_account_role,
    v_provision.epid, v_provision.designation, v_provision.carrybee_role, TRUE
  );
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.handle_new_user() OWNER TO postgres;
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

COMMENT ON TABLE public.teams IS 'CarryBee business teams; a user may belong to multiple teams.';
COMMENT ON TABLE public.team_members IS 'Many-to-many team membership and team-specific lead/member role.';
COMMENT ON COLUMN public.profiles.epid IS 'CarryBee employee ID; unique when present.';
COMMENT ON COLUMN public.profiles.force_password_change IS 'Newly invited employees must choose their own strong password before using CRM routes.';

-- ROLLBACK (run manually during an approved maintenance window):
-- This removes roster/team data created by this migration and restores
-- the pre-CarryBee wacrm signup/profile-guard behavior. Note that the
-- account_role backfill normalizes legacy roles from carrybee_role; restore
-- account_role from a pre-migration backup if the original values are needed.
-- DROP TRIGGER IF EXISTS carrybee_auth_email_guard ON auth.users;
-- DROP FUNCTION IF EXISTS public.enforce_carrybee_auth_email();
-- DROP TRIGGER IF EXISTS zz_carrybee_profile_role_sync ON public.profiles;
-- DROP FUNCTION IF EXISTS public.sync_carrybee_account_role();
-- DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
-- CREATE OR REPLACE FUNCTION public.handle_new_user() RETURNS TRIGGER
-- LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
-- DECLARE v_name TEXT; v_account_id UUID;
-- BEGIN
--   v_name := COALESCE(NEW.raw_user_meta_data->>'full_name', '');
--   INSERT INTO public.accounts (name, owner_user_id)
--     VALUES (COALESCE(NULLIF(v_name, ''), NEW.email, 'My account'), NEW.id)
--     RETURNING id INTO v_account_id;
--   INSERT INTO public.profiles (user_id, full_name, email, account_id, account_role)
--     VALUES (NEW.id, v_name, NEW.email, v_account_id, 'owner');
--   RETURN NEW;
-- EXCEPTION WHEN OTHERS THEN
--   RAISE WARNING 'Failed to bootstrap account/profile for user %: %', NEW.id, SQLERRM;
--   RETURN NEW;
-- END; $$;
-- CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users
--   FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();
-- CREATE OR REPLACE FUNCTION public.enforce_profile_privilege_columns()
-- RETURNS TRIGGER LANGUAGE plpgsql SET search_path = public AS $$
-- BEGIN
--   IF current_user <> 'authenticated' THEN RETURN NEW; END IF;
--   IF TG_OP = 'INSERT' THEN
--     RAISE EXCEPTION 'profiles are created by the signup trigger; they cannot be inserted directly'
--       USING ERRCODE = 'insufficient_privilege';
--   END IF;
--   IF NEW.account_role IS DISTINCT FROM OLD.account_role
--      OR NEW.account_id IS DISTINCT FROM OLD.account_id THEN
--     RAISE EXCEPTION 'account_role and account_id cannot be changed directly'
--       USING ERRCODE = 'insufficient_privilege';
--   END IF;
--   RETURN NEW;
-- END; $$;
-- ALTER FUNCTION public.enforce_profile_privilege_columns() OWNER TO postgres;
-- CREATE OR REPLACE FUNCTION public.is_account_member(
--   target_account_id UUID, min_role public.account_role_enum DEFAULT 'viewer'
-- ) RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
--   SELECT EXISTS (
--     SELECT 1 FROM public.profiles p
--     WHERE p.user_id = auth.uid() AND p.account_id = target_account_id
--       AND CASE p.account_role WHEN 'owner' THEN 4 WHEN 'admin' THEN 3
--         WHEN 'agent' THEN 2 WHEN 'viewer' THEN 1 END >=
--         CASE min_role WHEN 'owner' THEN 4 WHEN 'admin' THEN 3
--           WHEN 'agent' THEN 2 WHEN 'viewer' THEN 1 END
--   );
-- $$;
-- ALTER FUNCTION public.is_account_member(UUID, public.account_role_enum) OWNER TO postgres;
-- DROP POLICY IF EXISTS carrybee_team_members_delete ON public.team_members;
-- DROP POLICY IF EXISTS carrybee_team_members_update ON public.team_members;
-- DROP POLICY IF EXISTS carrybee_team_members_insert ON public.team_members;
-- DROP POLICY IF EXISTS carrybee_team_members_read ON public.team_members;
-- DROP POLICY IF EXISTS carrybee_teams_admin_write ON public.teams;
-- DROP POLICY IF EXISTS carrybee_teams_read ON public.teams;
-- DROP FUNCTION IF EXISTS public.carrybee_is_team_member(UUID, UUID);
-- DROP FUNCTION IF EXISTS public.carrybee_can_be_team_member(UUID);
-- DROP FUNCTION IF EXISTS public.carrybee_is_team_lead(UUID, UUID);
-- DROP FUNCTION IF EXISTS public.carrybee_is_super_admin(UUID);
-- DROP TABLE IF EXISTS public.carrybee_user_provisions;
-- DROP INDEX IF EXISTS public.profiles_epid_unique_when_present;
-- DROP TABLE IF EXISTS public.team_members;
-- DROP TABLE IF EXISTS public.teams;
-- ALTER TABLE public.accounts DROP COLUMN IF EXISTS default_timezone;
-- ALTER TABLE public.profiles DROP COLUMN IF EXISTS preferred_locale;
-- ALTER TABLE public.profiles DROP COLUMN IF EXISTS force_password_change;
-- ALTER TABLE public.profiles DROP COLUMN IF EXISTS is_active;
-- ALTER TABLE public.profiles DROP COLUMN IF EXISTS carrybee_role;
-- ALTER TABLE public.profiles DROP COLUMN IF EXISTS designation;
-- ALTER TABLE public.profiles DROP COLUMN IF EXISTS epid;
-- DROP TYPE IF EXISTS public.team_member_role;
