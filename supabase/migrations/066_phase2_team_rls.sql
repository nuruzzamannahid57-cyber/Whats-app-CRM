-- Phase 2 Stage 3: replace account-wide CRM policies with live team-membership
-- authorization. Migration 065 owns the schema/backfill/helpers/relationship
-- triggers; this migration consumes those objects and does not recreate them.
--
-- team_id remains nullable for the coordinated client rollout, but an
-- authenticated RLS write must supply an explicitly authorized team. Rows
-- with NULL team_id fail closed. Service-role writes still bypass RLS and must
-- be team-checked by their application paths before production use (Stage 4).
--
-- Storage media buckets are made private and browser access is denied until
-- Stage 4 replaces legacy account/user paths with team-aware upload and signed
-- URL flows. Do not deploy this partial rollout to production merchant data.

DO $$
BEGIN
  IF current_setting('check_function_bodies') <> 'on' THEN
    RAISE EXCEPTION
      'Phase 2 migration 066 requires PostgreSQL function-body validation to remain ON';
  END IF;
END;
$$;

-- The 061 team-roster helpers accept arbitrary user IDs and expose membership
-- probes directly. Stage 3 policies use the auth.uid()-bound helpers from 065
-- and the guarded projections below instead.
REVOKE ALL ON FUNCTION public.carrybee_is_super_admin(UUID)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.carrybee_is_team_lead(UUID, UUID)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.carrybee_can_be_team_member(UUID)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.carrybee_is_team_member(UUID, UUID)
  FROM PUBLIC, anon, authenticated;

-- Membership mutations are validated in a trigger rather than exposing an
-- arbitrary-user profile/membership probe as a callable boolean RPC. Team
-- leads may assign member/viewer; only an active global super-admin may assign
-- team_lead, and neither may add inactive, password-gated, or global admins.
CREATE OR REPLACE FUNCTION public.phase2_guard_team_member_write()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_request_role TEXT := auth.role();
BEGIN
  -- Database owners and migration scripts can seed fixtures/backfills directly.
  -- Browser and service-role requests still pass the profile-state guard below.
  IF v_request_role IS NULL
     OR v_request_role NOT IN ('authenticated', 'service_role') THEN
    RETURN NEW;
  END IF;

  IF v_request_role = 'authenticated' THEN
    IF auth.uid() IS NULL OR public.can_manage_team_members(NEW.team_id) IS NOT TRUE THEN
      RAISE EXCEPTION 'Team membership management is not permitted'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.role_in_team = 'team_lead'::public.team_member_role
       AND NOT public.is_super_admin() THEN
      RAISE EXCEPTION 'Only a global super-admin may assign a team lead'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.profiles AS target
    WHERE target.user_id = NEW.user_id
      AND target.is_active
      AND NOT target.force_password_change
      AND target.carrybee_role <> 'super_admin'
  ) THEN
    RAISE EXCEPTION 'Only active, password-ready non-admin profiles may be added to a team'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;
ALTER FUNCTION public.phase2_guard_team_member_write() OWNER TO postgres;
DROP TRIGGER IF EXISTS phase2_team_member_write_guard ON public.team_members;
CREATE TRIGGER phase2_team_member_write_guard
  BEFORE INSERT OR UPDATE ON public.team_members
  FOR EACH ROW EXECUTE FUNCTION public.phase2_guard_team_member_write();
REVOKE ALL ON FUNCTION public.phase2_guard_team_member_write()
  FROM PUBLIC, anon, authenticated, service_role;

-- A team roster may expose only the user's ID, display name, avatar, and that
-- team's role. It never returns email, account IDs, global roles, or gated and
-- inactive profiles.
CREATE OR REPLACE FUNCTION public.phase2_can_read_team_member(
  p_team_id UUID,
  p_user_id UUID
)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.can_read_team(p_team_id)
    AND EXISTS (
      SELECT 1
      FROM public.team_members AS target_membership
      JOIN public.profiles AS target
        ON target.user_id = target_membership.user_id
      WHERE target_membership.team_id = p_team_id
        AND target_membership.user_id = p_user_id
        AND target.is_active
        AND NOT target.force_password_change
    );
$$;
ALTER FUNCTION public.phase2_can_read_team_member(UUID, UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.phase2_can_read_team_member(UUID, UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.phase2_can_read_team_member(UUID, UUID)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.phase2_team_roster(p_team_id UUID)
RETURNS TABLE (
  user_id UUID,
  full_name TEXT,
  avatar_url TEXT,
  role_in_team public.team_member_role
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF public.can_read_team(p_team_id) IS NOT TRUE THEN
    RETURN;
  END IF;

  RETURN QUERY
  SELECT p.user_id, p.full_name, p.avatar_url, tm.role_in_team
  FROM public.team_members AS tm
  JOIN public.profiles AS p ON p.user_id = tm.user_id
  WHERE tm.team_id = p_team_id
    AND p.is_active
    AND NOT p.force_password_change
  ORDER BY p.full_name NULLS LAST, p.user_id;
END;
$$;
ALTER FUNCTION public.phase2_team_roster(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.phase2_team_roster(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.phase2_team_roster(UUID) TO authenticated;

-- Presence is visible only to the caller or an active current team-mate, and
-- never discloses an inactive or password-gated profile. Super-admin status
-- alone does not override this user-private surface.
CREATE OR REPLACE FUNCTION public.phase2_can_read_presence(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.is_active_user()
    AND EXISTS (
      SELECT 1
      FROM public.profiles AS target
      WHERE target.user_id = p_user_id
        AND target.is_active
        AND NOT target.force_password_change
    )
    AND (
      p_user_id = auth.uid()
      OR EXISTS (
        SELECT 1
        FROM public.team_members AS target_membership
        JOIN public.team_members AS caller_membership
          ON caller_membership.team_id = target_membership.team_id
        WHERE target_membership.user_id = p_user_id
          AND caller_membership.user_id = auth.uid()
      )
    );
$$;
ALTER FUNCTION public.phase2_can_read_presence(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.phase2_can_read_presence(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.phase2_can_read_presence(UUID) TO authenticated;

-- Remove every prior permissive account/user policy on the Phase 2 surfaces.
-- PostgreSQL ORs permissive policies together, so leaving even one legacy
-- account predicate would defeat the team scope below.
DO $$
DECLARE
  v_policy RECORD;
  v_table TEXT;
  v_tables TEXT[] := ARRAY[
    'contacts', 'conversations', 'pipelines', 'deals', 'tags',
    'custom_fields', 'broadcasts', 'automations', 'flows',
    'quick_replies', 'webhook_endpoints', 'contact_tags',
    'contact_custom_values', 'contact_notes', 'messages',
    'message_reactions', 'pipeline_stages', 'broadcast_recipients',
    'automation_steps', 'automation_logs', 'flow_runs',
    'flow_run_events', 'flow_nodes', 'notifications', 'teams',
    'team_members', 'profiles', 'accounts', 'account_invitations',
    'api_keys', 'ai_configs', 'ai_knowledge_documents',
    'ai_knowledge_chunks', 'ai_usage_log', 'whatsapp_config',
    'message_templates', 'member_presence'
  ];
BEGIN
  FOR v_policy IN
    SELECT schemaname, tablename, policyname
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = ANY (v_tables)
  LOOP
    EXECUTE format(
      'DROP POLICY %I ON %I.%I',
      v_policy.policyname, v_policy.schemaname, v_policy.tablename
    );
  END LOOP;

  FOREACH v_table IN ARRAY v_tables LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', v_table);
  END LOOP;
END;
$$;

-- Preserve legacy account/user identity columns as audit/compatibility data.
-- Browser-created rows must use their current account unless the team has the
-- explicit legacy-account mapping; browser updates cannot rewrite those IDs or
-- move a parent record between teams. Only an active global super-admin can
-- perform an explicit ownership change, subject to the Stage 2 child guards.
CREATE OR REPLACE FUNCTION public.phase2_guard_team_owned_identity()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_row JSONB := to_jsonb(NEW);
  v_old JSONB;
  v_team_id UUID;
  v_account_id UUID;
  v_legacy_account_id UUID;
  v_profile_account_id UUID;
BEGIN
  IF current_user <> 'authenticated' THEN
    RETURN NEW;
  END IF;

  IF auth.uid() IS NULL OR NOT public.is_active_user() THEN
    RAISE EXCEPTION 'Active, password-ready profile required'
      USING ERRCODE = '42501';
  END IF;

  SELECT p.account_id INTO v_profile_account_id
  FROM public.profiles AS p
  WHERE p.user_id = auth.uid();
  IF v_profile_account_id IS NULL THEN
    RAISE EXCEPTION 'Caller has no profile account'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    v_team_id := NULLIF(v_row->>'team_id', '')::UUID;
    v_account_id := NULLIF(v_row->>'account_id', '')::UUID;
    IF v_team_id IS NULL THEN
      RAISE EXCEPTION 'team_id is required for browser writes'
        USING ERRCODE = 'check_violation';
    END IF;

    SELECT t.legacy_account_id INTO v_legacy_account_id
    FROM public.teams AS t
    WHERE t.id = v_team_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'team_id does not reference an existing team'
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    IF v_legacy_account_id IS NOT NULL THEN
      IF v_account_id IS DISTINCT FROM v_legacy_account_id THEN
        RAISE EXCEPTION 'legacy team rows must retain their mapped account_id'
          USING ERRCODE = 'check_violation';
      END IF;
    ELSIF NOT public.is_super_admin()
       AND v_account_id IS DISTINCT FROM v_profile_account_id THEN
      RAISE EXCEPTION 'account_id must match the caller profile for an unmapped team'
        USING ERRCODE = 'check_violation';
    END IF;

    IF v_row ? 'user_id'
       AND NULLIF(v_row->>'user_id', '')::UUID IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'user_id is an immutable creator/audit field'
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_row ? 'created_by'
       AND NULLIF(v_row->>'created_by', '')::UUID IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'created_by must identify the authenticated creator'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    v_old := to_jsonb(OLD);
    IF v_row->>'account_id' IS DISTINCT FROM v_old->>'account_id'
       OR (v_row ? 'user_id'
           AND v_row->>'user_id' IS DISTINCT FROM v_old->>'user_id')
       OR (v_row ? 'created_by'
           AND v_row->>'created_by' IS DISTINCT FROM v_old->>'created_by') THEN
      RAISE EXCEPTION 'account and creator audit fields cannot be rewritten'
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_row->>'team_id' IS DISTINCT FROM v_old->>'team_id'
       AND NOT public.is_super_admin() THEN
      RAISE EXCEPTION 'team ownership changes require an active global super-admin'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
ALTER FUNCTION public.phase2_guard_team_owned_identity() OWNER TO postgres;

DO $$
DECLARE
  v_table TEXT;
  v_tables TEXT[] := ARRAY[
    'contacts', 'conversations', 'pipelines', 'deals', 'tags',
    'custom_fields', 'broadcasts', 'automations', 'flows',
    'quick_replies', 'webhook_endpoints'
  ];
BEGIN
  FOREACH v_table IN ARRAY v_tables LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS phase2_team_identity_guard ON public.%I', v_table);
    EXECUTE format(
      'CREATE TRIGGER phase2_team_identity_guard '
      'BEFORE INSERT OR UPDATE ON public.%I '
      'FOR EACH ROW EXECUTE FUNCTION public.phase2_guard_team_owned_identity()',
      v_table
    );
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION public.phase2_guard_team_owned_identity()
  FROM PUBLIC, anon, authenticated, service_role;

-- Direct team-owned parents: readers see their team union; only active
-- members/leads and active super-admins can mutate. NULL team_id never grants
-- access, despite remaining nullable at the schema level during rollout.
DO $$
DECLARE
  v_table TEXT;
  v_tables TEXT[] := ARRAY[
    'contacts', 'conversations', 'pipelines', 'deals', 'tags',
    'custom_fields', 'broadcasts', 'automations', 'flows',
    'quick_replies'
  ];
BEGIN
  FOREACH v_table IN ARRAY v_tables LOOP
    EXECUTE format(
      'CREATE POLICY phase2_team_read ON public.%I '
      'FOR SELECT TO authenticated '
      'USING (public.can_read_team(team_id))',
      v_table
    );
    EXECUTE format(
      'CREATE POLICY phase2_team_insert ON public.%I '
      'FOR INSERT TO authenticated '
      'WITH CHECK (public.can_work_team(team_id))',
      v_table
    );
    EXECUTE format(
      'CREATE POLICY phase2_team_update ON public.%I '
      'FOR UPDATE TO authenticated '
      'USING (public.can_work_team(team_id)) '
      'WITH CHECK (public.can_work_team(team_id))',
      v_table
    );
    EXECUTE format(
      'CREATE POLICY phase2_team_delete ON public.%I '
      'FOR DELETE TO authenticated '
      'USING (public.can_work_team(team_id))',
      v_table
    );
  END LOOP;
END;
$$;

-- Outbound webhook endpoints contain encrypted signing secrets and are a
-- settings-class surface: all team members may see the endpoint roster, but
-- only team leads and active super-admins may manage it.
CREATE POLICY phase2_webhook_endpoint_read ON public.webhook_endpoints
  FOR SELECT TO authenticated
  USING (public.can_read_team(team_id));
CREATE POLICY phase2_webhook_endpoint_insert ON public.webhook_endpoints
  FOR INSERT TO authenticated
  WITH CHECK (public.can_manage_team_members(team_id));
CREATE POLICY phase2_webhook_endpoint_update ON public.webhook_endpoints
  FOR UPDATE TO authenticated
  USING (public.can_manage_team_members(team_id))
  WITH CHECK (public.can_manage_team_members(team_id));
CREATE POLICY phase2_webhook_endpoint_delete ON public.webhook_endpoints
  FOR DELETE TO authenticated
  USING (public.can_manage_team_members(team_id));

-- Child rows derive team scope from their owning parent. Both sides of every
-- cross-link must resolve to the same authorized team.
CREATE POLICY phase2_team_read ON public.contact_tags
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.tags AS t ON t.id = contact_tags.tag_id
      WHERE c.id = contact_tags.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = t.team_id
        AND public.can_read_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_insert ON public.contact_tags
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.tags AS t ON t.id = contact_tags.tag_id
      WHERE c.id = contact_tags.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = t.team_id
        AND public.can_work_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_update ON public.contact_tags
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.tags AS t ON t.id = contact_tags.tag_id
      WHERE c.id = contact_tags.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = t.team_id
        AND public.can_work_team(c.team_id)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.tags AS t ON t.id = contact_tags.tag_id
      WHERE c.id = contact_tags.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = t.team_id
        AND public.can_work_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_delete ON public.contact_tags
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.tags AS t ON t.id = contact_tags.tag_id
      WHERE c.id = contact_tags.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = t.team_id
        AND public.can_work_team(c.team_id)
    )
  );

CREATE POLICY phase2_team_read ON public.contact_custom_values
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.custom_fields AS f ON f.id = contact_custom_values.custom_field_id
      WHERE c.id = contact_custom_values.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = f.team_id
        AND public.can_read_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_insert ON public.contact_custom_values
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.custom_fields AS f ON f.id = contact_custom_values.custom_field_id
      WHERE c.id = contact_custom_values.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = f.team_id
        AND public.can_work_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_update ON public.contact_custom_values
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.custom_fields AS f ON f.id = contact_custom_values.custom_field_id
      WHERE c.id = contact_custom_values.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = f.team_id
        AND public.can_work_team(c.team_id)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.custom_fields AS f ON f.id = contact_custom_values.custom_field_id
      WHERE c.id = contact_custom_values.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = f.team_id
        AND public.can_work_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_delete ON public.contact_custom_values
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.contacts AS c
      JOIN public.custom_fields AS f ON f.id = contact_custom_values.custom_field_id
      WHERE c.id = contact_custom_values.contact_id
        AND c.team_id IS NOT NULL
        AND c.team_id = f.team_id
        AND public.can_work_team(c.team_id)
    )
  );

CREATE POLICY phase2_team_read ON public.contact_notes
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.contacts AS c
      WHERE c.id = contact_notes.contact_id
        AND c.account_id = contact_notes.account_id
        AND public.can_read_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_insert ON public.contact_notes
  FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.contacts AS c
      WHERE c.id = contact_notes.contact_id
        AND c.account_id = contact_notes.account_id
        AND public.can_work_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_update ON public.contact_notes
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.contacts AS c
      WHERE c.id = contact_notes.contact_id
        AND c.account_id = contact_notes.account_id
        AND public.can_work_team(c.team_id)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.contacts AS c
      WHERE c.id = contact_notes.contact_id
        AND c.account_id = contact_notes.account_id
        AND public.can_work_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_delete ON public.contact_notes
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.contacts AS c
      WHERE c.id = contact_notes.contact_id
        AND c.account_id = contact_notes.account_id
        AND public.can_work_team(c.team_id)
    )
  );
-- user_id is audit-only; team members may edit note text and remove notes,
-- but cannot rewrite the note's author, account, or contact through PostgREST.
REVOKE UPDATE ON public.contact_notes FROM PUBLIC, anon, authenticated;
GRANT UPDATE (note_text) ON public.contact_notes TO authenticated;

CREATE POLICY phase2_team_read ON public.messages
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.conversations AS c
      WHERE c.id = messages.conversation_id
        AND public.can_read_team(c.team_id)
    )
  );
-- Authenticated clients cannot forge messages or bypass the server's WhatsApp
-- send path. Trusted service_role writes are RLS-bypassing and remain a Stage
-- 4 application-authorization gate.

CREATE POLICY phase2_team_read ON public.message_reactions
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.messages AS m
      JOIN public.conversations AS c ON c.id = m.conversation_id
      WHERE m.id = message_reactions.message_id
        AND message_reactions.conversation_id = c.id
        AND public.can_read_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_insert ON public.message_reactions
  FOR INSERT TO authenticated
  WITH CHECK (
    actor_type = 'agent'
    AND actor_id = auth.uid()
    AND EXISTS (
      SELECT 1
      FROM public.messages AS m
      JOIN public.conversations AS c ON c.id = m.conversation_id
      WHERE m.id = message_reactions.message_id
        AND message_reactions.conversation_id = c.id
        AND public.can_work_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_update ON public.message_reactions
  FOR UPDATE TO authenticated
  USING (
    actor_type = 'agent'
    AND actor_id = auth.uid()
    AND EXISTS (
      SELECT 1
      FROM public.messages AS m
      JOIN public.conversations AS c ON c.id = m.conversation_id
      WHERE m.id = message_reactions.message_id
        AND message_reactions.conversation_id = c.id
        AND public.can_work_team(c.team_id)
    )
  )
  WITH CHECK (
    actor_type = 'agent'
    AND actor_id = auth.uid()
    AND EXISTS (
      SELECT 1
      FROM public.messages AS m
      JOIN public.conversations AS c ON c.id = m.conversation_id
      WHERE m.id = message_reactions.message_id
        AND message_reactions.conversation_id = c.id
        AND public.can_work_team(c.team_id)
    )
  );
CREATE POLICY phase2_team_delete ON public.message_reactions
  FOR DELETE TO authenticated
  USING (
    actor_type = 'agent'
    AND actor_id = auth.uid()
    AND EXISTS (
      SELECT 1
      FROM public.messages AS m
      JOIN public.conversations AS c ON c.id = m.conversation_id
      WHERE m.id = message_reactions.message_id
        AND message_reactions.conversation_id = c.id
        AND public.can_work_team(c.team_id)
    )
  );

CREATE POLICY phase2_team_read ON public.pipeline_stages
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.pipelines AS p
      WHERE p.id = pipeline_stages.pipeline_id
        AND public.can_read_team(p.team_id)
    )
  );
CREATE POLICY phase2_team_insert ON public.pipeline_stages
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.pipelines AS p
      WHERE p.id = pipeline_stages.pipeline_id
        AND public.can_work_team(p.team_id)
    )
  );
CREATE POLICY phase2_team_update ON public.pipeline_stages
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.pipelines AS p
      WHERE p.id = pipeline_stages.pipeline_id
        AND public.can_work_team(p.team_id)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.pipelines AS p
      WHERE p.id = pipeline_stages.pipeline_id
        AND public.can_work_team(p.team_id)
    )
  );
CREATE POLICY phase2_team_delete ON public.pipeline_stages
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.pipelines AS p
      WHERE p.id = pipeline_stages.pipeline_id
        AND public.can_work_team(p.team_id)
    )
  );

CREATE POLICY phase2_team_read ON public.broadcast_recipients
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.broadcasts AS b
      JOIN public.contacts AS c ON c.id = broadcast_recipients.contact_id
      WHERE b.id = broadcast_recipients.broadcast_id
        AND b.team_id IS NOT NULL
        AND b.team_id = c.team_id
        AND public.can_read_team(b.team_id)
    )
  );
CREATE POLICY phase2_team_insert ON public.broadcast_recipients
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.broadcasts AS b
      JOIN public.contacts AS c ON c.id = broadcast_recipients.contact_id
      WHERE b.id = broadcast_recipients.broadcast_id
        AND b.team_id IS NOT NULL
        AND b.team_id = c.team_id
        AND public.can_work_team(b.team_id)
    )
  );
CREATE POLICY phase2_team_update ON public.broadcast_recipients
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.broadcasts AS b
      JOIN public.contacts AS c ON c.id = broadcast_recipients.contact_id
      WHERE b.id = broadcast_recipients.broadcast_id
        AND b.team_id IS NOT NULL
        AND b.team_id = c.team_id
        AND public.can_work_team(b.team_id)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.broadcasts AS b
      JOIN public.contacts AS c ON c.id = broadcast_recipients.contact_id
      WHERE b.id = broadcast_recipients.broadcast_id
        AND b.team_id IS NOT NULL
        AND b.team_id = c.team_id
        AND public.can_work_team(b.team_id)
    )
  );
CREATE POLICY phase2_team_delete ON public.broadcast_recipients
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.broadcasts AS b
      JOIN public.contacts AS c ON c.id = broadcast_recipients.contact_id
      WHERE b.id = broadcast_recipients.broadcast_id
        AND b.team_id IS NOT NULL
        AND b.team_id = c.team_id
        AND public.can_work_team(b.team_id)
    )
  );

CREATE POLICY phase2_team_read ON public.automation_steps
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.automations AS a
      WHERE a.id = automation_steps.automation_id
        AND public.can_read_team(a.team_id)
    )
  );
CREATE POLICY phase2_team_insert ON public.automation_steps
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.automations AS a
      WHERE a.id = automation_steps.automation_id
        AND public.can_work_team(a.team_id)
    )
  );
CREATE POLICY phase2_team_update ON public.automation_steps
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.automations AS a
      WHERE a.id = automation_steps.automation_id
        AND public.can_work_team(a.team_id)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.automations AS a
      WHERE a.id = automation_steps.automation_id
        AND public.can_work_team(a.team_id)
    )
  );
CREATE POLICY phase2_team_delete ON public.automation_steps
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.automations AS a
      WHERE a.id = automation_steps.automation_id
        AND public.can_work_team(a.team_id)
    )
  );

-- Logs and runtime queues are service-written. Authenticated members may read
-- logs for their team's automation, but never write them directly.
CREATE POLICY phase2_team_read ON public.automation_logs
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.automations AS a
      WHERE a.id = automation_logs.automation_id
        AND public.can_read_team(a.team_id)
    )
  );

-- flow_nodes are definition children; flow_runs/events are runtime children.
CREATE POLICY phase2_team_read ON public.flow_nodes
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.flows AS f
      WHERE f.id = flow_nodes.flow_id
        AND public.can_read_team(f.team_id)
    )
  );
CREATE POLICY phase2_team_insert ON public.flow_nodes
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.flows AS f
      WHERE f.id = flow_nodes.flow_id
        AND public.can_work_team(f.team_id)
    )
  );
CREATE POLICY phase2_team_update ON public.flow_nodes
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.flows AS f
      WHERE f.id = flow_nodes.flow_id
        AND public.can_work_team(f.team_id)
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.flows AS f
      WHERE f.id = flow_nodes.flow_id
        AND public.can_work_team(f.team_id)
    )
  );
CREATE POLICY phase2_team_delete ON public.flow_nodes
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.flows AS f
      WHERE f.id = flow_nodes.flow_id
        AND public.can_work_team(f.team_id)
    )
  );

CREATE POLICY phase2_team_read ON public.flow_runs
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.flows AS f
      WHERE f.id = flow_runs.flow_id
        AND public.can_read_team(f.team_id)
    )
  );
CREATE POLICY phase2_team_read ON public.flow_run_events
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.flow_runs AS r
      JOIN public.flows AS f ON f.id = r.flow_id
      WHERE r.id = flow_run_events.flow_run_id
        AND public.can_read_team(f.team_id)
    )
  );

-- Notifications remain recipient-private and disappear when the recipient is
-- inactive, password-gated, or no longer a member of the referenced team.
CREATE POLICY phase2_notification_select ON public.notifications
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    AND public.is_active_user()
    AND (
      (
        conversation_id IS NOT NULL
        AND EXISTS (
          SELECT 1
          FROM public.conversations AS v
          JOIN public.contacts AS c ON c.id = v.contact_id
          WHERE v.id = notifications.conversation_id
            AND (notifications.contact_id IS NULL OR notifications.contact_id = v.contact_id)
            AND notifications.account_id = v.account_id
            AND v.account_id = c.account_id
            AND public.can_read_team(COALESCE(v.team_id, c.team_id))
        )
      )
      OR (
        conversation_id IS NULL
        AND contact_id IS NOT NULL
        AND EXISTS (
          SELECT 1
          FROM public.contacts AS c
          WHERE c.id = notifications.contact_id
            AND notifications.account_id = c.account_id
            AND public.can_read_team(c.team_id)
        )
      )
    )
  );
CREATE POLICY phase2_notification_update ON public.notifications
  FOR UPDATE TO authenticated
  USING (
    user_id = auth.uid()
    AND public.is_active_user()
    AND (
      (
        conversation_id IS NOT NULL
        AND EXISTS (
          SELECT 1
          FROM public.conversations AS v
          JOIN public.contacts AS c ON c.id = v.contact_id
          WHERE v.id = notifications.conversation_id
            AND (notifications.contact_id IS NULL OR notifications.contact_id = v.contact_id)
            AND notifications.account_id = v.account_id
            AND v.account_id = c.account_id
            AND public.can_read_team(COALESCE(v.team_id, c.team_id))
        )
      )
      OR (
        conversation_id IS NULL
        AND contact_id IS NOT NULL
        AND EXISTS (
          SELECT 1
          FROM public.contacts AS c
          WHERE c.id = notifications.contact_id
            AND notifications.account_id = c.account_id
            AND public.can_read_team(c.team_id)
        )
      )
    )
  )
  WITH CHECK (
    user_id = auth.uid()
    AND public.is_active_user()
    AND (
      (
        conversation_id IS NOT NULL
        AND EXISTS (
          SELECT 1
          FROM public.conversations AS v
          JOIN public.contacts AS c ON c.id = v.contact_id
          WHERE v.id = notifications.conversation_id
            AND (notifications.contact_id IS NULL OR notifications.contact_id = v.contact_id)
            AND notifications.account_id = v.account_id
            AND v.account_id = c.account_id
            AND public.can_read_team(COALESCE(v.team_id, c.team_id))
        )
      )
      OR (
        conversation_id IS NULL
        AND contact_id IS NOT NULL
        AND EXISTS (
          SELECT 1
          FROM public.contacts AS c
          WHERE c.id = notifications.contact_id
            AND notifications.account_id = c.account_id
            AND public.can_read_team(c.team_id)
        )
      )
    )
  );

-- Team and membership metadata are guarded by the active role helpers.
CREATE POLICY phase2_team_read ON public.teams
  FOR SELECT TO authenticated
  USING (public.can_read_team(id));
CREATE POLICY phase2_team_insert ON public.teams
  FOR INSERT TO authenticated
  WITH CHECK (public.is_super_admin());
CREATE POLICY phase2_team_update ON public.teams
  FOR UPDATE TO authenticated
  USING (public.is_super_admin())
  WITH CHECK (public.is_super_admin());
CREATE POLICY phase2_team_delete ON public.teams
  FOR DELETE TO authenticated
  USING (public.is_super_admin());

CREATE POLICY phase2_team_member_read ON public.team_members
  FOR SELECT TO authenticated
  USING (public.phase2_can_read_team_member(team_id, user_id));
CREATE POLICY phase2_team_member_insert ON public.team_members
  FOR INSERT TO authenticated
  WITH CHECK (
    public.can_manage_team_members(team_id)
    AND (
      public.is_super_admin()
      OR role_in_team IN ('member'::public.team_member_role, 'viewer'::public.team_member_role)
    )
  );
CREATE POLICY phase2_team_member_update ON public.team_members
  FOR UPDATE TO authenticated
  USING (
    public.can_manage_team_members(team_id)
    AND (
      public.is_super_admin()
      OR role_in_team IN ('member'::public.team_member_role, 'viewer'::public.team_member_role)
    )
  )
  WITH CHECK (
    public.can_manage_team_members(team_id)
    AND (
      public.is_super_admin()
      OR role_in_team IN ('member'::public.team_member_role, 'viewer'::public.team_member_role)
    )
  );
CREATE POLICY phase2_team_member_delete ON public.team_members
  FOR DELETE TO authenticated
  USING (
    public.can_manage_team_members(team_id)
    AND (
      public.is_super_admin()
      OR role_in_team IN ('member'::public.team_member_role, 'viewer'::public.team_member_role)
    )
  );

-- A team lead may change only the membership role column, never move a user
-- between teams by updating a composite key. Moves use an explicit delete and
-- insert, each checked against the caller's current permissions.
REVOKE UPDATE ON public.team_members FROM authenticated;
GRANT UPDATE (role_in_team) ON public.team_members TO authenticated;

-- Full profiles are user-private. The separately guarded team_roster RPC above
-- is the only browser-safe route to another member's display identity.
CREATE POLICY phase2_profile_select ON public.profiles
  FOR SELECT TO authenticated
  USING (user_id = auth.uid() AND public.is_active_user());
CREATE POLICY phase2_profile_update ON public.profiles
  FOR UPDATE TO authenticated
  USING (user_id = auth.uid() AND public.is_active_user())
  WITH CHECK (user_id = auth.uid() AND public.is_active_user());
REVOKE INSERT, UPDATE, DELETE ON public.profiles FROM PUBLIC, anon, authenticated;
GRANT UPDATE (full_name, avatar_url, preferred_locale)
  ON public.profiles TO authenticated;

-- Accounts are compatibility records, not team grants. Only the account owner
-- or an active super-admin can read; only those same principals can update.
CREATE POLICY phase2_account_select ON public.accounts
  FOR SELECT TO authenticated
  USING (
    public.is_super_admin()
    OR (owner_user_id = auth.uid() AND public.is_active_user())
  );
CREATE POLICY phase2_account_update ON public.accounts
  FOR UPDATE TO authenticated
  USING (
    public.is_super_admin()
    OR (owner_user_id = auth.uid() AND public.is_active_user())
  )
  WITH CHECK (
    public.is_super_admin()
    OR (owner_user_id = auth.uid() AND public.is_active_user())
  );
REVOKE UPDATE ON public.accounts FROM PUBLIC, anon, authenticated;
GRANT UPDATE (name) ON public.accounts TO authenticated;

-- Legacy invitations no longer create team access. The token-peek RPC remains
-- available for its non-CRM response, but direct table reads/writes are denied.
CREATE POLICY phase2_invitation_browser_deny ON public.account_invitations
  FOR ALL TO anon, authenticated
  USING (false)
  WITH CHECK (false);
REVOKE ALL ON public.account_invitations FROM PUBLIC, anon, authenticated;

-- User-owned API keys are never account-wide authorization grants. API routes
-- still need to resolve an explicit current team on every request (Stage 4).
CREATE POLICY phase2_api_key_select ON public.api_keys
  FOR SELECT TO authenticated
  USING (created_by = auth.uid() AND public.is_active_user());
-- Key creation, revocation, rotation, and scope edits stay on guarded server
-- routes. Browser table access is read-only and owner-private.
REVOKE INSERT, UPDATE, DELETE ON public.api_keys FROM PUBLIC, anon, authenticated;

-- Secret/account-wide administration data is super-admin-only through direct
-- PostgREST access. Trusted service-role paths remain unchanged by RLS.
DO $$
DECLARE
  v_table TEXT;
  v_tables TEXT[] := ARRAY[
    'ai_configs', 'ai_knowledge_documents', 'ai_knowledge_chunks',
    'whatsapp_config', 'message_templates'
  ];
BEGIN
  FOREACH v_table IN ARRAY v_tables LOOP
    EXECUTE format(
      'CREATE POLICY phase2_super_admin_only ON public.%I '
      'FOR ALL TO authenticated '
      'USING (public.is_super_admin()) '
      'WITH CHECK (public.is_super_admin())',
      v_table
    );
  END LOOP;
END;
$$;
CREATE POLICY phase2_super_admin_read ON public.ai_usage_log
  FOR SELECT TO authenticated
  USING (public.is_super_admin());

-- Presence is self/team-visible only; writes stay behind touch_presence.
CREATE POLICY phase2_presence_select ON public.member_presence
  FOR SELECT TO authenticated
  USING (public.phase2_can_read_presence(user_id));

-- Keep browser access to the old account/user-keyed media paths closed until
-- the application migrates to team-aware paths and signed URL delivery. The
-- buckets must be private too: a public bucket URL bypasses storage.objects RLS.
UPDATE storage.buckets
SET public = FALSE
WHERE id IN ('flow-media', 'chat-media');

DO $$
DECLARE
  v_policy RECORD;
BEGIN
  FOR v_policy IN
    SELECT policyname
    FROM pg_policies
    WHERE schemaname = 'storage'
      AND tablename = 'objects'
      AND (
        COALESCE(qual, '') ILIKE '%flow-media%'
        OR COALESCE(with_check, '') ILIKE '%flow-media%'
        OR COALESCE(qual, '') ILIKE '%chat-media%'
        OR COALESCE(with_check, '') ILIKE '%chat-media%'
      )
  LOOP
    EXECUTE format('DROP POLICY %I ON storage.objects', v_policy.policyname);
  END LOOP;
END;
$$;
CREATE POLICY phase2_flow_media_browser_deny ON storage.objects
  FOR ALL TO anon, authenticated
  USING (bucket_id = 'flow-media' AND false)
  WITH CHECK (bucket_id = 'flow-media' AND false);
CREATE POLICY phase2_chat_media_browser_deny ON storage.objects
  FOR ALL TO anon, authenticated
  USING (bucket_id = 'chat-media' AND false)
  WITH CHECK (bucket_id = 'chat-media' AND false);

-- Definer functions that previously authorized via account_id must now consult
-- the live team role. Function-body validation is deliberately left enabled.
CREATE OR REPLACE FUNCTION public.touch_presence(p_status TEXT DEFAULT 'online')
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_account_id UUID;
BEGIN
  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'Active, password-ready profile required'
      USING ERRCODE = '42501';
  END IF;
  IF p_status IS NULL OR p_status NOT IN ('online', 'away') THEN
    RAISE EXCEPTION 'Invalid presence status: %', p_status
      USING ERRCODE = '22023';
  END IF;

  SELECT p.account_id INTO v_account_id
  FROM public.profiles AS p
  WHERE p.user_id = auth.uid();
  IF v_account_id IS NULL THEN
    RAISE EXCEPTION 'No profile for caller' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.member_presence (user_id, account_id, status, last_seen_at)
  VALUES (auth.uid(), v_account_id, p_status, now())
  ON CONFLICT (user_id) DO UPDATE
    SET status = EXCLUDED.status,
        last_seen_at = now(),
        account_id = EXCLUDED.account_id;
END;
$$;
ALTER FUNCTION public.touch_presence(TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.touch_presence(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.touch_presence(TEXT) TO authenticated;

-- Rebuild the account-era dashboard aggregate around the live team union.
-- Invoker security keeps underlying RLS in force; the explicit team set also
-- makes multi-team aggregation intentional and keeps empty memberships empty.
CREATE OR REPLACE FUNCTION public.dashboard_overview(
  p_days INTEGER,
  p_tz TEXT DEFAULT 'UTC'
) RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_team_ids UUID[];
  v_tz TEXT := 'UTC';
  v_now TIMESTAMPTZ := now();
  v_start TIMESTAMPTZ;
  v_prev_start TIMESTAMPTZ;
  v_prev_end TIMESTAMPTZ;
  v_unit TEXT;
  v_step INTERVAL;
  v_target INTEGER;
  v_attention JSONB;
  v_replies JSONB;
  v_volume JSONB;
  v_kpis JSONB;
  v_pipeline JSONB;
  v_campaigns JSONB;
  v_setup JSONB;
BEGIN
  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'Active, password-ready profile required' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(array_agg(t.team_id), ARRAY[]::UUID[]) INTO v_team_ids
  FROM public.user_team_ids() AS t(team_id);

  IF p_days IS NULL OR p_days NOT IN (1, 7, 30, 90) THEN
    RAISE EXCEPTION 'p_days must be one of 1, 7, 30, 90' USING ERRCODE = '22023';
  END IF;

  IF p_tz IS NOT NULL THEN
    BEGIN
      PERFORM v_now AT TIME ZONE p_tz;
      v_tz := p_tz;
    EXCEPTION WHEN invalid_parameter_value THEN
      v_tz := 'UTC';
    END;
  END IF;

  v_start := (date_trunc('day', v_now AT TIME ZONE v_tz) - make_interval(days => p_days - 1)) AT TIME ZONE v_tz;
  v_prev_start := v_start - make_interval(days => p_days);
  v_prev_end := v_now - make_interval(days => p_days);
  v_unit := CASE WHEN p_days = 1 THEN 'hour' ELSE 'day' END;
  v_step := CASE WHEN p_days = 1 THEN interval '1 hour' ELSE interval '1 day' END;

  -- Dashboard thresholds/configuration remain account-era settings. Do not
  -- infer them from profiles.account_id; until they gain a team owner, use the
  -- product default for every team.
  v_target := 5;

  WITH awaiting AS (
    SELECT
      c.id,
      c.contact_id,
      c.assigned_agent_id,
      c.last_message_text,
      c.last_inbound_at,
      (c.ai_autoreply_disabled AND c.ai_handoff_summary IS NOT NULL) AS handed_off,
      COALESCE((
        SELECT min(m.created_at)
        FROM messages m
        WHERE m.conversation_id = c.id
          AND m.sender_type = 'customer'
          AND m.created_at > COALESCE(c.last_reply_at, '-infinity'::timestamptz)
      ), c.last_inbound_at) AS waiting_since
    FROM conversations c
    WHERE c.team_id = ANY(v_team_ids)
      AND c.status <> 'closed'
      AND c.last_inbound_at IS NOT NULL
      AND (c.last_reply_at IS NULL OR c.last_reply_at < c.last_inbound_at)
  ),
  failed AS (
    SELECT m.id, m.conversation_id, m.content_text, m.error_code, m.error_title, m.created_at,
           ct.name AS contact_name, ct.phone AS contact_phone
    FROM messages m
    JOIN conversations c ON c.id = m.conversation_id
    LEFT JOIN contacts ct ON ct.id = c.contact_id
    WHERE c.team_id = ANY(v_team_ids)
      AND m.sender_type <> 'customer'
      AND m.status = 'failed'
      AND m.created_at >= v_now - interval '24 hours'
  )
  SELECT jsonb_build_object(
    'waiting', (SELECT count(*) FROM awaiting),
    'oldestWaitingSince', (SELECT min(waiting_since) FROM awaiting),
    'waitingOverTarget', (SELECT count(*) FROM awaiting WHERE waiting_since < v_now - make_interval(mins => v_target)),
    'unassigned', (
      SELECT count(*) FROM conversations c
      WHERE c.team_id = ANY(v_team_ids) AND c.status = 'open' AND c.assigned_agent_id IS NULL
    ),
    'windowsClosing', (
      SELECT count(*) FROM awaiting
      WHERE last_inbound_at > v_now - interval '24 hours'
        AND last_inbound_at <= v_now - interval '22 hours'
    ),
    'failed', (SELECT count(*) FROM failed),
    'failedMessages', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', f.id,
        'conversationId', f.conversation_id,
        'contactName', f.contact_name,
        'contactPhone', f.contact_phone,
        'preview', left(f.content_text, 120),
        'errorCode', f.error_code,
        'errorTitle', f.error_title,
        'at', f.created_at
      ) ORDER BY f.created_at DESC)
      FROM (SELECT * FROM failed ORDER BY created_at DESC LIMIT 10) f
    ), '[]'::jsonb),
    'queue', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'conversationId', q.id,
        'contactName', ct.name,
        'contactPhone', ct.phone,
        'avatarUrl', ct.avatar_url,
        'preview', left(q.last_message_text, 120),
        'waitingSince', q.waiting_since,
        'windowClosesAt', q.last_inbound_at + interval '24 hours',
        'assignedAgentId', q.assigned_agent_id,
        'handedOff', COALESCE(q.handed_off, false)
      ) ORDER BY q.waiting_since)
      FROM (SELECT * FROM awaiting ORDER BY waiting_since LIMIT 6) q
      LEFT JOIN contacts ct ON ct.id = q.contact_id
    ), '[]'::jsonb)
  ) INTO v_attention;

  WITH msgs AS (
    SELECT m.id, m.conversation_id, m.sender_type, m.ai_generated, m.status, m.created_at
    FROM messages m
    JOIN conversations c ON c.id = m.conversation_id
    WHERE c.team_id = ANY(v_team_ids)
      AND m.created_at >= v_prev_start - interval '1 day'
  ),
  streams AS (
    SELECT
      'human'::text AS kind,
      conversation_id,
      created_at,
      sender_type = 'customer' AS is_customer,
      lag(sender_type = 'customer') OVER (PARTITION BY conversation_id ORDER BY created_at, id) AS prev_customer
    FROM msgs
    WHERE sender_type = 'customer' OR (sender_type = 'agent' AND status <> 'failed')
    UNION ALL
    SELECT
      'ai'::text,
      conversation_id,
      created_at,
      sender_type = 'customer',
      lag(sender_type = 'customer') OVER (PARTITION BY conversation_id ORDER BY created_at, id)
    FROM msgs
    WHERE sender_type = 'customer' OR (ai_generated AND status <> 'failed')
  ),
  turns AS (
    SELECT
      s.kind,
      s.created_at AS asked_at,
      r.sender_id AS reply_agent,
      extract(epoch FROM r.created_at - s.created_at) / 60.0 AS minutes
    FROM streams s
    CROSS JOIN LATERAL (
      SELECT m2.sender_id, m2.created_at
      FROM messages m2
      WHERE m2.conversation_id = s.conversation_id
        AND m2.created_at > s.created_at
        AND m2.status <> 'failed'
        AND CASE WHEN s.kind = 'human' THEN m2.sender_type = 'agent' ELSE m2.ai_generated END
      ORDER BY m2.created_at, m2.id
      LIMIT 1
    ) r
    WHERE s.is_customer
      AND s.prev_customer IS NOT TRUE
      AND s.created_at >= v_prev_start
  ),
  members AS (
    SELECT
      roster.user_id,
      max(roster.full_name) AS full_name,
      max(roster.avatar_url) AS avatar_url,
      CASE
        WHEN count(DISTINCT roster.role_in_team) = 1
          THEN min(roster.role_in_team::TEXT)
        ELSE 'multiple'
      END AS role
    FROM public.user_team_ids() AS t(team_id)
    CROSS JOIN LATERAL public.phase2_team_roster(t.team_id) AS roster
    GROUP BY roster.user_id
  )
  SELECT jsonb_build_object(
    'medianHuman', (
      SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY minutes)
      FROM turns WHERE kind = 'human' AND asked_at >= v_start
    ),
    'medianHumanPrevious', (
      SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY minutes)
      FROM turns WHERE kind = 'human' AND asked_at >= v_prev_start AND asked_at < v_prev_end
    ),
    'team', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'userId', mb.user_id,
        'name', mb.full_name,
        'avatarUrl', mb.avatar_url,
        'role', mb.role,
        'presence', mp.status,
        'lastSeenAt', mp.last_seen_at,
        'open', (
          SELECT count(*) FROM conversations c
          WHERE c.team_id = ANY(v_team_ids) AND c.status <> 'closed' AND c.assigned_agent_id = mb.user_id
        ),
        'replies', (
          SELECT count(*) FROM turns
          WHERE kind = 'human' AND reply_agent = mb.user_id AND asked_at >= v_start
        ),
        'medianMinutes', (
          SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY minutes)
          FROM turns
          WHERE kind = 'human' AND reply_agent = mb.user_id AND asked_at >= v_start
        )
      ) ORDER BY mb.full_name NULLS LAST)
      FROM members mb
      LEFT JOIN member_presence mp ON mp.user_id = mb.user_id
    ), '[]'::jsonb),
    'ai', jsonb_build_object(
      'replies', (
        SELECT count(*)
        FROM messages m
        JOIN conversations c ON c.id = m.conversation_id
        WHERE c.team_id = ANY(v_team_ids) AND m.ai_generated AND m.created_at >= v_start
      ),
      'medianMinutes', (
        SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY minutes)
        FROM turns WHERE kind = 'ai' AND asked_at >= v_start
      )
    )
  ) INTO v_replies;

  WITH buckets AS (
    SELECT b
    FROM generate_series(
      date_trunc(v_unit, v_start AT TIME ZONE v_tz),
      date_trunc(v_unit, v_now AT TIME ZONE v_tz),
      v_step
    ) AS b
  ),
  period_msgs AS (
    SELECT m.sender_type, m.created_at AT TIME ZONE v_tz AS local_at
    FROM messages m
    JOIN conversations c ON c.id = m.conversation_id
    WHERE c.team_id = ANY(v_team_ids)
      AND m.created_at >= v_start
  ),
  msg_counts AS (
    SELECT date_trunc(v_unit, local_at) AS b,
           count(*) FILTER (WHERE sender_type = 'customer') AS incoming,
           count(*) FILTER (WHERE sender_type <> 'customer') AS outgoing
    FROM period_msgs
    GROUP BY 1
  ),
  conv_counts AS (
    SELECT date_trunc(v_unit, created_at AT TIME ZONE v_tz) AS b, count(*) AS n
    FROM conversations
    WHERE team_id = ANY(v_team_ids) AND created_at >= v_start
    GROUP BY 1
  ),
  resolved_counts AS (
    SELECT date_trunc(v_unit, closed_at AT TIME ZONE v_tz) AS b, count(*) AS n
    FROM conversations
    WHERE team_id = ANY(v_team_ids) AND status = 'closed' AND closed_at >= v_start
    GROUP BY 1
  ),
  won_counts AS (
    SELECT date_trunc(v_unit, closed_at AT TIME ZONE v_tz) AS b, count(*) AS n
    FROM deals
    WHERE team_id = ANY(v_team_ids) AND status = 'won' AND closed_at >= v_start
    GROUP BY 1
  )
  SELECT jsonb_build_object(
    'series', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        't', to_char(bk.b, 'YYYY-MM-DD"T"HH24:MI'),
        'incoming', COALESCE(mc.incoming, 0),
        'outgoing', COALESCE(mc.outgoing, 0),
        'newConversations', COALESCE(cc.n, 0),
        'resolved', COALESCE(rc.n, 0),
        'dealsWon', COALESCE(wc.n, 0)
      ) ORDER BY bk.b)
      FROM buckets bk
      LEFT JOIN msg_counts mc ON mc.b = bk.b
      LEFT JOIN conv_counts cc ON cc.b = bk.b
      LEFT JOIN resolved_counts rc ON rc.b = bk.b
      LEFT JOIN won_counts wc ON wc.b = bk.b
    ), '[]'::jsonb),
    'hourly', (
      SELECT jsonb_agg(COALESCE(h.n, 0) ORDER BY hr.hour)
      FROM generate_series(0, 23) AS hr(hour)
      LEFT JOIN (
        SELECT extract(hour FROM local_at)::int AS hour, count(*) AS n
        FROM period_msgs
        WHERE sender_type = 'customer'
        GROUP BY 1
      ) h ON h.hour = hr.hour
    )
  ) INTO v_volume;

  SELECT jsonb_build_object(
    'newConversations', (
      SELECT count(*) FROM conversations
      WHERE team_id = ANY(v_team_ids) AND created_at >= v_start
    ),
    'newConversationsPrevious', (
      SELECT count(*) FROM conversations
      WHERE team_id = ANY(v_team_ids) AND created_at >= v_prev_start AND created_at < v_prev_end
    ),
    'resolved', (
      SELECT count(*) FROM conversations
      WHERE team_id = ANY(v_team_ids) AND status = 'closed' AND closed_at >= v_start
    ),
    'resolvedPrevious', (
      SELECT count(*) FROM conversations
      WHERE team_id = ANY(v_team_ids) AND status = 'closed' AND closed_at >= v_prev_start AND closed_at < v_prev_end
    ),
    'dealsWon', (
      SELECT count(*) FROM deals
      WHERE team_id = ANY(v_team_ids) AND status = 'won' AND closed_at >= v_start
    ),
    'dealsWonPrevious', (
      SELECT count(*) FROM deals
      WHERE team_id = ANY(v_team_ids) AND status = 'won' AND closed_at >= v_prev_start AND closed_at < v_prev_end
    ),
    'dealsWonValue', (
      SELECT COALESCE(sum(value), 0) FROM deals
      WHERE team_id = ANY(v_team_ids) AND status = 'won' AND closed_at >= v_start
    ),
    'broadcastDelivered', (
      SELECT COALESCE(sum(delivered_count), 0) FROM broadcasts
      WHERE team_id = ANY(v_team_ids) AND status IN ('sending', 'sent')
        AND COALESCE(scheduled_at, created_at) >= v_start
    ),
    'broadcastRead', (
      SELECT COALESCE(sum(read_count), 0) FROM broadcasts
      WHERE team_id = ANY(v_team_ids) AND status IN ('sending', 'sent')
        AND COALESCE(scheduled_at, created_at) >= v_start
    ),
    'broadcastDeliveredPrevious', (
      SELECT COALESCE(sum(delivered_count), 0) FROM broadcasts
      WHERE team_id = ANY(v_team_ids) AND status IN ('sending', 'sent')
        AND COALESCE(scheduled_at, created_at) >= v_prev_start
        AND COALESCE(scheduled_at, created_at) < v_prev_end
    ),
    'broadcastReadPrevious', (
      SELECT COALESCE(sum(read_count), 0) FROM broadcasts
      WHERE team_id = ANY(v_team_ids) AND status IN ('sending', 'sent')
        AND COALESCE(scheduled_at, created_at) >= v_prev_start
        AND COALESCE(scheduled_at, created_at) < v_prev_end
    )
  ) INTO v_kpis;

  SELECT jsonb_build_object(
    'pipelines', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('id', pl.id, 'name', pl.name) ORDER BY pl.created_at, pl.id)
      FROM pipelines pl
      WHERE pl.team_id = ANY(v_team_ids)
    ), '[]'::jsonb),
    'stages', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', s.id,
        'pipelineId', s.pipeline_id,
        'name', s.name,
        'color', s.color,
        'dealCount', (SELECT count(*) FROM deals d WHERE d.stage_id = s.id AND d.status = 'open'),
        'totalValue', (SELECT COALESCE(sum(d.value), 0) FROM deals d WHERE d.stage_id = s.id AND d.status = 'open')
      ) ORDER BY s.position, s.created_at)
      FROM pipeline_stages s
      JOIN pipelines pl ON pl.id = s.pipeline_id
      WHERE pl.team_id = ANY(v_team_ids)
    ), '[]'::jsonb),
    'stats', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'pipelineId', pl.id,
        'won', (
          SELECT count(*) FROM deals d
          WHERE d.pipeline_id = pl.id AND d.status = 'won' AND d.closed_at >= v_start
        ),
        'lost', (
          SELECT count(*) FROM deals d
          WHERE d.pipeline_id = pl.id AND d.status = 'lost' AND d.closed_at >= v_start
        ),
        'avgDaysToWin', (
          SELECT avg(extract(epoch FROM d.closed_at - d.created_at) / 86400.0) FROM deals d
          WHERE d.pipeline_id = pl.id AND d.status = 'won' AND d.closed_at >= v_start
        ),
        'idleDeals', (
          SELECT count(*) FROM deals d
          WHERE d.pipeline_id = pl.id AND d.status = 'open' AND d.updated_at < v_now - interval '7 days'
        )
      ))
      FROM pipelines pl
      WHERE pl.team_id = ANY(v_team_ids)
    ), '[]'::jsonb)
  ) INTO v_pipeline;

  SELECT jsonb_build_object(
    'latestBroadcast', (
      SELECT jsonb_build_object(
        'id', b.id,
        'name', b.name,
        'status', b.status,
        'at', COALESCE(b.scheduled_at, b.created_at),
        'recipients', b.total_recipients,
        'delivered', b.delivered_count,
        'read', b.read_count,
        'replied', b.replied_count,
        'failed', b.failed_count
      )
      FROM broadcasts b
      WHERE b.team_id = ANY(v_team_ids) AND b.status IN ('sending', 'sent', 'failed')
      ORDER BY COALESCE(b.scheduled_at, b.created_at) DESC
      LIMIT 1
    ),
    'automationRuns', (
      SELECT count(*) FROM automation_logs AS l
      JOIN automations AS a ON a.id = l.automation_id
      WHERE a.team_id = ANY(v_team_ids) AND l.created_at >= v_start
    ),
    'automationFailed', (
      SELECT count(*) FROM automation_logs AS l
      JOIN automations AS a ON a.id = l.automation_id
      WHERE a.team_id = ANY(v_team_ids) AND l.created_at >= v_start AND l.status = 'failed'
    ),
    'flowFailed', (
      SELECT count(*) FROM flow_runs AS r
      JOIN flows AS f ON f.id = r.flow_id
      WHERE f.team_id = ANY(v_team_ids) AND r.status = 'failed' AND r.ended_at >= v_start
    ),
    'topFailingFlow', (
      SELECT jsonb_build_object('id', f.id, 'name', f.name, 'failed', count(*))
      FROM flow_runs r
      JOIN flows f ON f.id = r.flow_id
      WHERE f.team_id = ANY(v_team_ids) AND r.status = 'failed' AND r.ended_at >= v_start
      GROUP BY f.id, f.name
      ORDER BY count(*) DESC, f.name
      LIMIT 1
    ),
    -- Templates remain account-wide and have no team owner in Stage 3.
    'templatesApproved', 0,
    'templatesRejected', 0
  ) INTO v_campaigns;

  SELECT jsonb_build_object(
    -- WhatsApp config is account-wide and super-admin-managed; it is not a
    -- team grant or a team dashboard aggregate.
    'whatsappConnected', FALSE,
    'hasContacts', EXISTS (SELECT 1 FROM contacts WHERE team_id = ANY(v_team_ids)),
    'hasApprovedTemplate', FALSE,
    'memberCount', (SELECT count(DISTINCT tm.user_id) FROM team_members AS tm WHERE tm.team_id = ANY(v_team_ids)),
    'hasConversations', EXISTS (SELECT 1 FROM conversations WHERE team_id = ANY(v_team_ids))
  ) INTO v_setup;

  RETURN jsonb_build_object(
    'generatedAt', v_now,
    'timeZone', v_tz,
    'days', p_days,
    'unit', v_unit,
    'periodStart', v_start,
    'previousStart', v_prev_start,
    'previousEnd', v_prev_end,
    'replyTargetMinutes', v_target,
    'attention', v_attention,
    'replies', v_replies,
    'volume', v_volume,
    'kpis', v_kpis,
    'pipeline', v_pipeline,
    'campaigns', v_campaigns,
    'setup', v_setup
  );
END;
$$;
ALTER FUNCTION public.dashboard_overview(INTEGER, TEXT)
  SET search_path = public, pg_temp;
REVOKE ALL ON FUNCTION public.dashboard_overview(INTEGER, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.dashboard_overview(INTEGER, TEXT)
  TO authenticated;

-- The flow-graph writer is a definer RPC so it can update child rows atomically;
-- authorize its parent through team_members before any destructive write.
CREATE OR REPLACE FUNCTION public.replace_flow_nodes(
  p_flow_id UUID,
  p_nodes JSONB
) RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_team_id UUID;
  v_cancelled INTEGER;
BEGIN
  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'Active, password-ready profile required'
      USING ERRCODE = '42501';
  END IF;
  IF p_nodes IS NULL OR jsonb_typeof(p_nodes) <> 'array' THEN
    RAISE EXCEPTION 'p_nodes must be a JSON array' USING ERRCODE = '22023';
  END IF;

  SELECT f.team_id INTO v_team_id
  FROM public.flows AS f
  WHERE f.id = p_flow_id
  FOR UPDATE;
  IF v_team_id IS NULL OR public.can_work_team(v_team_id) IS NOT TRUE THEN
    RAISE EXCEPTION 'Flow not found or not writable'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.flow_nodes WHERE flow_id = p_flow_id;
  INSERT INTO public.flow_nodes (flow_id, node_key, node_type, config, position_x, position_y)
  SELECT
    p_flow_id,
    n->>'node_key',
    n->>'node_type',
    COALESCE(n->'config', '{}'::jsonb),
    COALESCE((n->>'position_x')::INTEGER, 0),
    COALESCE((n->>'position_y')::INTEGER, 0)
  FROM jsonb_array_elements(p_nodes) AS n;

  UPDATE public.flow_runs AS r
  SET status = 'cancelled',
      ended_at = NOW(),
      end_reason = 'current_node_removed'
  WHERE r.flow_id = p_flow_id
    AND r.status = 'active'
    AND NOT EXISTS (
      SELECT 1 FROM public.flow_nodes AS fn
      WHERE fn.flow_id = p_flow_id
        AND fn.node_key = r.current_node_key
    );
  GET DIAGNOSTICS v_cancelled = ROW_COUNT;
  RETURN v_cancelled;
END;
$$;
ALTER FUNCTION public.replace_flow_nodes(UUID, JSONB) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.replace_flow_nodes(UUID, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.replace_flow_nodes(UUID, JSONB)
  TO authenticated;

-- Keep the graph wrapper on the authenticated boundary too; its call to
-- replace_flow_nodes performs the current active team-role check.
ALTER FUNCTION public.replace_flow_graph(UUID, JSONB, JSONB)
  SET search_path = public, pg_temp;
REVOKE ALL ON FUNCTION public.replace_flow_graph(UUID, JSONB, JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.replace_flow_graph(UUID, JSONB, JSONB)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.acquire_broadcast_delivery_lease(
  p_broadcast_id UUID
) RETURNS TIMESTAMPTZ
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_lease TIMESTAMPTZ;
BEGIN
  UPDATE public.broadcasts AS b
  SET delivery_lease_until = now() + INTERVAL '5 minutes'
  WHERE b.id = p_broadcast_id
    AND public.can_work_team(b.team_id)
    AND (b.delivery_lease_until IS NULL OR b.delivery_lease_until < now())
    AND (b.delivery_locked_at IS NULL OR b.delivery_locked_at < now() - INTERVAL '30 minutes')
  RETURNING b.delivery_lease_until INTO v_lease;
  RETURN v_lease;
END;
$$;
ALTER FUNCTION public.acquire_broadcast_delivery_lease(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.acquire_broadcast_delivery_lease(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.acquire_broadcast_delivery_lease(UUID)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.renew_broadcast_delivery_lease(
  p_broadcast_id UUID,
  p_held TIMESTAMPTZ
) RETURNS TIMESTAMPTZ
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_lease TIMESTAMPTZ;
BEGIN
  UPDATE public.broadcasts AS b
  SET delivery_lease_until = now() + INTERVAL '5 minutes'
  WHERE b.id = p_broadcast_id
    AND public.can_work_team(b.team_id)
    AND b.delivery_lease_until = p_held
  RETURNING b.delivery_lease_until INTO v_lease;
  RETURN v_lease;
END;
$$;
ALTER FUNCTION public.renew_broadcast_delivery_lease(UUID, TIMESTAMPTZ) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.renew_broadcast_delivery_lease(UUID, TIMESTAMPTZ)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.renew_broadcast_delivery_lease(UUID, TIMESTAMPTZ)
  TO authenticated;

-- Alternate-path privilege lockdown. Account-only membership and legacy account
-- management RPCs are retired from browser callers; the invitation preview is
-- retained only for its bounded, non-CRM token response. The old broadcast
-- creator and account-scoped deduplication routines are disabled until their
-- service paths carry an explicit team and actor context.
REVOKE ALL ON FUNCTION public.is_account_member(UUID, public.account_role_enum)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_member_role(UUID, public.account_role_enum)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.remove_account_member(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.transfer_account_ownership(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.redeem_invitation(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.peek_invitation(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.peek_invitation(TEXT)
  TO anon, authenticated;

REVOKE ALL ON FUNCTION public.match_ai_knowledge_fts(UUID, TEXT, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.match_ai_knowledge_fts(UUID, TEXT, INTEGER)
  TO service_role;
ALTER FUNCTION public.match_ai_knowledge_semantic(UUID, TEXT, INTEGER)
  SECURITY INVOKER;
ALTER FUNCTION public.match_ai_knowledge_semantic(UUID, TEXT, INTEGER)
  SET search_path = public, pg_temp;
REVOKE ALL ON FUNCTION public.match_ai_knowledge_semantic(UUID, TEXT, INTEGER)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.match_ai_knowledge_semantic(UUID, TEXT, INTEGER)
  TO service_role;

REVOKE ALL ON FUNCTION public.create_broadcast_with_recipients(
  UUID, UUID, TEXT, TEXT, TEXT, INTEGER, UUID[], JSONB
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.merge_duplicate_contacts()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.merge_duplicate_conversations()
  FROM PUBLIC, anon, authenticated, service_role;

-- This is an invoker SQL function. Authenticated clients may query only
-- broadcasts already visible through team RLS; internal service code retains
-- its service-role path for server-side resume checks.
REVOKE ALL ON FUNCTION public.broadcast_delivery_in_flight(UUID)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.broadcast_delivery_in_flight(UUID)
  TO authenticated, service_role;

-- Trigger functions are not RPCs. Remove default PUBLIC EXECUTE without
-- changing trigger invocation; the Stage 2 trigger remains enabled and 062's
-- profile account-move guard is untouched.
REVOKE ALL ON FUNCTION public.handle_new_user()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.notify_conversation_assigned()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.enforce_conversation_assignee_membership()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.enforce_carrybee_auth_email()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.clear_carrybee_first_password_change()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.guard_carrybee_legacy_account_move()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.enforce_account_identity_columns()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.enforce_profile_privilege_columns()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.sync_carrybee_account_role()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.broadcast_recipient_aggregate_trigger()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.track_conversation_message_times()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.update_updated_at_column()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.stamp_conversation_closed_at()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.stamp_deal_closed_at()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public._bcast_cols_for_status(TEXT)
  FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON POLICY phase2_team_read ON public.contacts IS
  'Team reads use current team_members; account_id is not an authorization grant.';
COMMENT ON FUNCTION public.phase2_team_roster(UUID) IS
  'Safe same-team roster projection; excludes account IDs, email, global roles, inactive, and password-gated profiles.';
COMMENT ON FUNCTION public.phase2_can_read_presence(UUID) IS
  'Presence is visible only to the active user or active current team-mates; global super-admin status alone grants no presence visibility.';
