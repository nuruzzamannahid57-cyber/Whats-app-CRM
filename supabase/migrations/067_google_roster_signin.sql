-- Google Workspace sign-in with a roster-gated guard (Stage: Google login).
--
-- 1. carrybee_provision_teams — the intended team memberships of roster
--    people who are NOT in auth.users yet (they arrive through Google
--    sign-in). Service-role only, applied at profile creation.
-- 2. handle_new_user — accepts a new auth.users row only when the email is
--    lowercase @carrybee.com, pre-provisioned by IT, and (for Google)
--    verified; role/team/epid/designation come from the provision, never
--    from client metadata; Google users skip the forced-password gate.
-- 3. carrybee_google_identity_guard — enforces the same rules when a Google
--    identity is attached to an EXISTING user (email-then-Google linking,
--    so both orderings yield exactly one profile) and clears the
--    forced-password gate for verified Google identities.
-- 4. carrybee_audit_log — roster apply audit trail (actor, counts, input
--    hash; no PII).

-- ---------------------------------------------------------------------
-- Roster intentions for people not yet in auth.users
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.carrybee_provision_teams (
  provision_email TEXT NOT NULL
    REFERENCES public.carrybee_user_provisions(email) ON DELETE CASCADE,
  team_id UUID NOT NULL
    REFERENCES public.teams(id) ON DELETE CASCADE,
  role_in_team public.team_member_role NOT NULL DEFAULT 'member',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (provision_email, team_id)
);

CREATE INDEX IF NOT EXISTS carrybee_provision_teams_team_idx
  ON public.carrybee_provision_teams (team_id);

COMMENT ON TABLE public.carrybee_provision_teams IS
  'Roster-applied team memberships for CarryBee people before their Google sign-in creates an auth user.';

ALTER TABLE public.carrybee_provision_teams ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.carrybee_provision_teams FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.carrybee_provision_teams TO service_role;
DROP POLICY IF EXISTS phase2_browser_deny ON public.carrybee_provision_teams;
CREATE POLICY phase2_browser_deny ON public.carrybee_provision_teams
  FOR ALL TO anon, authenticated
  USING (false) WITH CHECK (false);

-- ---------------------------------------------------------------------
-- Roster apply audit trail (no PII: counts and an input hash only)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.carrybee_audit_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_user_id UUID,
  action TEXT NOT NULL,
  input_hash TEXT NOT NULL,
  counts JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS carrybee_audit_log_action_idx
  ON public.carrybee_audit_log (action, created_at DESC);

COMMENT ON TABLE public.carrybee_audit_log IS
  'Audit trail for roster applies: actor, action, roster input hash and counts. Deliberately stores no roster contents or PII.';

ALTER TABLE public.carrybee_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.carrybee_audit_log FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.carrybee_audit_log TO service_role;
DROP POLICY IF EXISTS phase2_browser_deny ON public.carrybee_audit_log;
CREATE POLICY phase2_browser_deny ON public.carrybee_audit_log
  FOR ALL TO anon, authenticated
  USING (false) WITH CHECK (false);

-- ---------------------------------------------------------------------
-- handle_new_user: domain + provision + (for Google) verified-email guard,
-- provision-sourced role/team, no password gate for Google sign-in.
-- ---------------------------------------------------------------------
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
  v_is_google BOOLEAN;
  v_verified BOOLEAN;
BEGIN
  -- Only CarryBee addresses are ever accepted, whatever the provider.
  -- (This also keeps lower(NEW.email) safe to use as a key below.)
  IF NEW.email IS NULL OR lower(NEW.email) !~ '^[^@[:space:]]+@carrybee\.com$' THEN
    RAISE EXCEPTION 'Only @carrybee.com accounts are permitted'
      USING ERRCODE = 'check_violation';
  END IF;

  -- Google sign-in creates the user with provider=google in
  -- raw_app_meta_data. The `hd` claim is deliberately never consulted: it
  -- is only a UI hint on the login page and is absent for many accounts.
  v_is_google := COALESCE(NEW.raw_app_meta_data->>'provider', 'email') = 'google';

  -- Self-registration with a password is never allowed: new people arrive
  -- through Google sign-in or an invite (both insert with an empty
  -- password; the invitee sets a password later via UPDATE). This keeps
  -- Supabase disable_signup=false (required for Google's first-login
  -- user creation) from opening a password backdoor for roster addresses.
  IF NOT v_is_google AND COALESCE(NEW.encrypted_password, '') <> '' THEN
    RAISE EXCEPTION 'Self-registration is not permitted; sign in with Google or use your invite'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_provision
  FROM public.carrybee_user_provisions
  WHERE email = lower(btrim(NEW.email));
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This email has not been pre-provisioned by CarryBee IT'
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_is_google THEN
    -- Google sign-in must present a verified email. At user-insert time the
    -- auth.identities row does not exist yet (GoTrue writes it afterwards in
    -- the same transaction), so the primary source is the Google id_token
    -- claim GoTrue copies into raw_user_meta_data; the identity row is
    -- checked as a fallback when GoTrue stored it already, and
    -- carrybee_google_identity_guard re-checks it as soon as it lands.
    v_verified := COALESCE(
      NULLIF(NEW.raw_user_meta_data->>'email_verified', '')::BOOLEAN,
      EXISTS (
        SELECT 1
        FROM auth.identities AS i
        WHERE i.user_id = NEW.id
          AND i.provider = 'google'
          AND lower(COALESCE(i.identity_data->>'email', '')) = lower(btrim(NEW.email))
          AND COALESCE(i.identity_data->>'email_verified', 'false')::BOOLEAN
      ),
      NEW.email_confirmed_at IS NOT NULL,
      FALSE
    );
    IF NOT v_verified THEN
      RAISE EXCEPTION 'Google sign-in requires a verified @carrybee.com email'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  v_name := COALESCE(
    NULLIF(v_provision.full_name, ''),
    NEW.raw_user_meta_data->>'full_name',
    ''
  );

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
    user_id,
    full_name,
    email,
    account_id,
    account_role,
    epid,
    designation,
    carrybee_role,
    force_password_change
  ) VALUES (
    NEW.id,
    v_name,
    lower(NEW.email),
    v_account,
    v_account_role,
    v_provision.epid,
    v_provision.designation,
    v_provision.carrybee_role,
    -- Google users have no password yet: never send them through the
    -- change-password gate. The legacy invite/password path still does.
    NOT v_is_google
  );

  -- Apply the roster's intended team memberships at profile creation
  -- (carrybee_provision_teams, written by the roster sync only).
  INSERT INTO public.team_members (team_id, user_id, role_in_team)
  SELECT pt.team_id, NEW.id, pt.role_in_team
  FROM public.carrybee_provision_teams AS pt
  WHERE pt.provision_email = lower(btrim(NEW.email))
  ON CONFLICT (team_id, user_id) DO NOTHING;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.handle_new_user() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC;
-- No direct EXECUTE grants: this is an internal trigger function
-- (asserted by verify-schema.sql — triggers fire without them).

-- ---------------------------------------------------------------------
-- Google identity guard: applies when an EXISTING user links (or first
-- attaches) a Google identity — the email-then-Google and
-- Google-then-email orderings therefore converge on the same single
-- profile — and clears the change-password gate for verified Google users.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.carrybee_google_identity_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email TEXT;
  v_identity_email TEXT;
  v_verified BOOLEAN;
BEGIN
  IF NEW.provider <> 'google' THEN
    RETURN NEW;
  END IF;

  SELECT lower(btrim(u.email)) INTO v_email
  FROM auth.users AS u
  WHERE u.id = NEW.user_id;

  IF v_email IS NULL OR v_email !~ '^[^@[:space:]]+@carrybee\.com$' THEN
    RAISE EXCEPTION 'Only @carrybee.com accounts are permitted'
      USING ERRCODE = 'check_violation';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.carrybee_user_provisions AS p
    WHERE p.email = v_email
  ) THEN
    RAISE EXCEPTION 'This email has not been pre-provisioned by CarryBee IT'
      USING ERRCODE = 'check_violation';
  END IF;

  v_identity_email := lower(COALESCE(NEW.identity_data->>'email', ''));
  v_verified := COALESCE(NEW.identity_data->>'email_verified', 'false')::BOOLEAN
    AND (v_identity_email = '' OR v_identity_email = v_email);

  IF NOT v_verified THEN
    RAISE EXCEPTION 'Google sign-in requires a verified @carrybee.com email'
      USING ERRCODE = 'check_violation';
  END IF;

  -- A verified Google identity is sufficient authentication: never send
  -- these accounts through the change-password gate (they have no
  -- password). is_active is left untouched; the proxy gate reads
  -- profiles.is_active AND NOT force_password_change.
  UPDATE public.profiles
  SET force_password_change = FALSE
  WHERE user_id = NEW.user_id
    AND is_active
    AND force_password_change;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.carrybee_google_identity_guard() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.carrybee_google_identity_guard() FROM PUBLIC;
-- Internal trigger function: no direct EXECUTE grants (see above).

DROP TRIGGER IF EXISTS carrybee_google_identity_guard ON auth.identities;
CREATE TRIGGER carrybee_google_identity_guard
  AFTER INSERT ON auth.identities
  FOR EACH ROW
  EXECUTE FUNCTION public.carrybee_google_identity_guard();
