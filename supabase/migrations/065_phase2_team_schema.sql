-- Phase 2 Stage 2: explicit team ownership, live helper functions,
-- per-account legacy-team backfill, and parent/child consistency guards.
--
-- The migration never merges accounts, changes profiles.account_id, moves
-- account-owned rows, or disables the guard in migration 062. team_id stays
-- nullable until the Stage 6 cutover. RLS policies are intentionally unchanged.

-- Viewer is a team-local role. Global carrybee_role is not used for team
-- access except for an active super_admin in the helpers below.
ALTER TYPE public.team_member_role ADD VALUE IF NOT EXISTS 'viewer';

-- This unique mapping is migration bookkeeping only. No authorization helper
-- reads legacy_account_id; live access always comes from team_members.
ALTER TABLE public.teams
  ADD COLUMN IF NOT EXISTS legacy_account_id UUID
    REFERENCES public.accounts(id) ON DELETE RESTRICT;
CREATE UNIQUE INDEX IF NOT EXISTS teams_legacy_account_id_key
  ON public.teams (legacy_account_id);
COMMENT ON COLUMN public.teams.legacy_account_id IS
  'One-time legacy-account backfill mapping only; never used for authorization.';

-- Keep the short display form when it is unique. If two accounts share the
-- same eight-hex prefix, use their full compact UUIDs to preserve uniqueness.
DO $$
BEGIN
  IF EXISTS (
    WITH account_ids AS (
      SELECT a.id,
             replace(a.id::text, '-', '') AS compact_id,
             left(replace(a.id::text, '-', ''), 8) AS short_id
      FROM public.accounts AS a
    ),
    candidates AS (
      SELECT id,
             CASE
               WHEN count(*) OVER (PARTITION BY short_id) = 1
                 THEN 'Legacy account ' || short_id
               ELSE 'Legacy account ' || compact_id
             END AS team_name
      FROM account_ids
    )
    SELECT 1
    FROM candidates AS candidate
    JOIN public.teams AS existing ON existing.name = candidate.team_name
    WHERE existing.legacy_account_id IS DISTINCT FROM candidate.id
  ) THEN
    RAISE EXCEPTION
      'Phase 2 backfill stopped: a deterministic legacy team name is already used by another team'
      USING ERRCODE = 'unique_violation';
  END IF;
END;
$$;

WITH account_ids AS (
  SELECT a.id,
         replace(a.id::text, '-', '') AS compact_id,
         left(replace(a.id::text, '-', ''), 8) AS short_id
  FROM public.accounts AS a
),
candidates AS (
  SELECT id,
         compact_id,
         CASE
           WHEN count(*) OVER (PARTITION BY short_id) = 1
             THEN 'Legacy account ' || short_id
           ELSE 'Legacy account ' || compact_id
         END AS team_name
  FROM account_ids
)
INSERT INTO public.teams (name, slug, legacy_account_id)
SELECT candidate.team_name,
       'legacy-account-' || candidate.compact_id,
       candidate.id
FROM candidates AS candidate
WHERE NOT EXISTS (
  SELECT 1 FROM public.teams AS team
  WHERE team.legacy_account_id = candidate.id
)
ON CONFLICT (legacy_account_id) DO NOTHING;

DO $$
BEGIN
  IF EXISTS (
    SELECT a.id
    FROM public.accounts AS a
    LEFT JOIN public.teams AS t ON t.legacy_account_id = a.id
    GROUP BY a.id
    HAVING count(t.id) <> 1
  ) THEN
    RAISE EXCEPTION
      'Phase 2 backfill stopped: every existing account must map to exactly one legacy team'
      USING ERRCODE = 'check_violation';
  END IF;
END;
$$;

-- Add memberships only for profiles in that exact account. Existing team
-- memberships and roles are preserved; legacy account_role/carrybee_role are
-- never used to promote a default membership.
INSERT INTO public.team_members (team_id, user_id, role_in_team)
SELECT t.id, p.user_id, 'member'::public.team_member_role
FROM public.profiles AS p
JOIN public.teams AS t ON t.legacy_account_id = p.account_id
ON CONFLICT (team_id, user_id) DO NOTHING;

-- Direct team ownership is added only to these CRM parent tables. Child rows
-- continue to derive scope through their parent IDs and are guarded below.
ALTER TABLE public.contacts
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.conversations
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.pipelines
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.deals
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.tags
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.custom_fields
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.broadcasts
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.automations
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.flows
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.quick_replies
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);
ALTER TABLE public.webhook_endpoints
  ADD COLUMN IF NOT EXISTS team_id UUID REFERENCES public.teams(id);

-- Every legacy row stays in its current account and receives that account's
-- own default team. A missing mapping or invalid pre-existing ownership fails
-- the migration rather than choosing a team heuristically.
DO $$
DECLARE
  v_table TEXT;
  v_invalid BOOLEAN;
  v_tables TEXT[] := ARRAY[
    'contacts', 'conversations', 'pipelines', 'deals', 'tags',
    'custom_fields', 'broadcasts', 'automations', 'flows',
    'quick_replies', 'webhook_endpoints'
  ];
BEGIN
  FOREACH v_table IN ARRAY v_tables LOOP
    EXECUTE format(
      'UPDATE public.%I AS target '
      'SET team_id = team.id '
      'FROM public.teams AS team '
      'WHERE target.team_id IS NULL '
      '  AND team.legacy_account_id = target.account_id',
      v_table
    );

    EXECUTE format(
      'SELECT EXISTS ('
      '  SELECT 1 '
      '  FROM public.%I AS target '
      '  LEFT JOIN public.teams AS expected '
      '    ON expected.legacy_account_id = target.account_id '
      '  WHERE target.team_id IS NULL '
      '     OR expected.id IS NULL '
      '     OR target.team_id IS DISTINCT FROM expected.id'
      ')',
      v_table
    ) INTO v_invalid;

    IF v_invalid THEN
      RAISE EXCEPTION
        'Phase 2 backfill stopped: public.% has an unmapped row or a team/account mismatch',
        v_table
        USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_contacts_team_id ON public.contacts(team_id);
CREATE INDEX IF NOT EXISTS idx_conversations_team_id ON public.conversations(team_id);
CREATE INDEX IF NOT EXISTS idx_pipelines_team_id ON public.pipelines(team_id);
CREATE INDEX IF NOT EXISTS idx_deals_team_id ON public.deals(team_id);
CREATE INDEX IF NOT EXISTS idx_tags_team_id ON public.tags(team_id);
CREATE INDEX IF NOT EXISTS idx_custom_fields_team_id ON public.custom_fields(team_id);
CREATE INDEX IF NOT EXISTS idx_broadcasts_team_id ON public.broadcasts(team_id);
CREATE INDEX IF NOT EXISTS idx_automations_team_id ON public.automations(team_id);
CREATE INDEX IF NOT EXISTS idx_flows_team_id ON public.flows(team_id);
CREATE INDEX IF NOT EXISTS idx_quick_replies_team_id ON public.quick_replies(team_id);
CREATE INDEX IF NOT EXISTS idx_webhook_endpoints_team_id ON public.webhook_endpoints(team_id);

COMMENT ON COLUMN public.contacts.team_id IS
  'Owning team; backfilled from the unchanged legacy account in migration 065.';
COMMENT ON COLUMN public.conversations.team_id IS
  'Owning team; must match the linked contact team.';
COMMENT ON COLUMN public.pipelines.team_id IS
  'Owning team for the pipeline, stages, and deals.';
COMMENT ON COLUMN public.deals.team_id IS
  'Owning team; must match its contact, pipeline, stage, and optional conversation.';
COMMENT ON COLUMN public.tags.team_id IS
  'Owning team; contact-tag links must remain in this team.';
COMMENT ON COLUMN public.custom_fields.team_id IS
  'Owning team; contact custom values must remain in this team.';
COMMENT ON COLUMN public.broadcasts.team_id IS
  'Owning team; recipients and contacts must remain in this team.';
COMMENT ON COLUMN public.automations.team_id IS
  'Owning team for automation definitions and their execution children.';
COMMENT ON COLUMN public.flows.team_id IS
  'Owning team for flow definitions and their runtime children.';
COMMENT ON COLUMN public.quick_replies.team_id IS
  'Owning team for reusable CRM replies.';
COMMENT ON COLUMN public.webhook_endpoints.team_id IS
  'Owning team for outbound webhook subscriptions.';

-- Authorization helpers use only live profile state and team_members. They do
-- not trust JWT team/role lists, account_id, account_role, or global non-admin
-- roles. SECURITY DEFINER is required to avoid RLS recursion on the roster.
CREATE OR REPLACE FUNCTION public.is_active_user()
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles AS p
    WHERE p.user_id = auth.uid()
      AND p.is_active
      AND NOT p.force_password_change
  );
$$;
ALTER FUNCTION public.is_active_user() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.is_active_user() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_active_user() TO authenticated;

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.is_active_user() AND EXISTS (
    SELECT 1
    FROM public.profiles AS p
    WHERE p.user_id = auth.uid()
      AND p.carrybee_role = 'super_admin'
  );
$$;
ALTER FUNCTION public.is_super_admin() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.is_super_admin() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_super_admin() TO authenticated;

CREATE OR REPLACE FUNCTION public.user_team_ids()
RETURNS SETOF UUID
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT tm.team_id
  FROM public.team_members AS tm
  WHERE tm.user_id = auth.uid()
    AND public.is_active_user()
  UNION
  SELECT t.id
  FROM public.teams AS t
  WHERE public.is_super_admin();
$$;
ALTER FUNCTION public.user_team_ids() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.user_team_ids() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.user_team_ids() TO authenticated;

CREATE OR REPLACE FUNCTION public.team_role(p_team_id UUID)
RETURNS TEXT
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT CASE
    WHEN public.is_super_admin() THEN 'super_admin'
    ELSE tm.role_in_team::TEXT
  END
  FROM public.teams AS t
  LEFT JOIN public.team_members AS tm
    ON tm.team_id = t.id AND tm.user_id = auth.uid()
  WHERE t.id = p_team_id
    AND public.is_active_user()
    AND (public.is_super_admin() OR tm.user_id IS NOT NULL);
$$;
ALTER FUNCTION public.team_role(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.team_role(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.team_role(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.can_read_team(p_team_id UUID)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.team_role(p_team_id) IS NOT NULL;
$$;
ALTER FUNCTION public.can_read_team(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_read_team(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_read_team(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.can_work_team(p_team_id UUID)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.team_role(p_team_id) IN ('super_admin', 'team_lead', 'member');
$$;
ALTER FUNCTION public.can_work_team(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_work_team(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_work_team(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.can_manage_team_members(p_team_id UUID)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.team_role(p_team_id) IN ('super_admin', 'team_lead');
$$;
ALTER FUNCTION public.can_manage_team_members(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_manage_team_members(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_manage_team_members(UUID) TO authenticated;

-- The definer trigger function performs only integrity lookups. It has no
-- client EXECUTE grant and never repairs or reassigns the row being checked.
CREATE OR REPLACE FUNCTION public.phase2_enforce_relationship_consistency()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_row JSONB;
  v_new_team_id UUID;
  v_new_account_id UUID;
  v_mapped_account_id UUID;
  v_team_a UUID;
  v_team_b UUID;
  v_account_a UUID;
  v_account_b UUID;
  v_effective_team_id UUID;
  v_parent_id UUID;
  v_parent_contact_id UUID;
  v_parent_conversation_id UUID;
  v_parent_automation_id UUID;
BEGIN
  IF TG_TABLE_NAME = 'teams' THEN
    IF TG_OP = 'DELETE' THEN
      IF OLD.legacy_account_id IS NOT NULL THEN
        RAISE EXCEPTION 'a legacy-account team cannot be deleted'
          USING ERRCODE = 'check_violation';
      END IF;
      RETURN OLD;
    ELSIF TG_OP = 'INSERT' THEN
      IF NEW.legacy_account_id IS NOT NULL THEN
        RAISE EXCEPTION 'legacy_account_id is reserved for the Stage 2 backfill'
          USING ERRCODE = 'check_violation';
      END IF;
    ELSIF NEW.legacy_account_id IS DISTINCT FROM OLD.legacy_account_id THEN
      RAISE EXCEPTION 'legacy_account_id is immutable migration bookkeeping'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  -- For direct owner tables, validate a supplied team against the one-time
  -- legacy mapping when present. New non-legacy teams remain valid owners.
  -- During the nullable rollout an older client may omit team_id: defer a
  -- team comparison until both related rows have one. The strict preflight
  -- below still requires every pre-existing direct-owner row to be assigned
  -- to its account's default team.
  IF TG_TABLE_NAME = ANY (ARRAY[
    'contacts', 'conversations', 'pipelines', 'deals', 'tags',
    'custom_fields', 'broadcasts', 'automations', 'flows',
    'quick_replies', 'webhook_endpoints'
  ]) THEN
    v_row := to_jsonb(NEW);
    v_new_team_id := NULLIF(v_row->>'team_id', '')::UUID;
    v_new_account_id := NULLIF(v_row->>'account_id', '')::UUID;

    IF v_new_team_id IS NOT NULL THEN
      SELECT t.legacy_account_id INTO v_mapped_account_id
      FROM public.teams AS t
      WHERE t.id = v_new_team_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'team_id does not reference an existing team'
          USING ERRCODE = 'foreign_key_violation';
      END IF;
      IF v_mapped_account_id IS NOT NULL
         AND v_new_account_id IS DISTINCT FROM v_mapped_account_id THEN
        RAISE EXCEPTION 'legacy account rows must retain their mapped account_id'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

    IF TG_OP = 'UPDATE' AND OLD.team_id IS NOT NULL AND NEW.team_id IS NULL THEN
      RAISE EXCEPTION 'team_id cannot be cleared after ownership has been assigned'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF TG_TABLE_NAME = 'contacts' THEN
    IF TG_OP = 'UPDATE' AND OLD.team_id IS DISTINCT FROM NEW.team_id THEN
      IF EXISTS (
        SELECT 1 FROM public.contact_tags AS ct
        JOIN public.tags AS t ON t.id = ct.tag_id
        WHERE ct.contact_id = OLD.id
          AND t.team_id IS NOT NULL
          AND t.team_id IS DISTINCT FROM NEW.team_id
      ) OR EXISTS (
        SELECT 1 FROM public.contact_custom_values AS cv
        JOIN public.custom_fields AS f ON f.id = cv.custom_field_id
        WHERE cv.contact_id = OLD.id
          AND f.team_id IS NOT NULL
          AND f.team_id IS DISTINCT FROM NEW.team_id
      ) OR EXISTS (
        SELECT 1 FROM public.conversations AS c
        WHERE c.contact_id = OLD.id
          AND c.team_id IS NOT NULL
          AND c.team_id IS DISTINCT FROM NEW.team_id
      ) OR EXISTS (
        SELECT 1 FROM public.deals AS d
        WHERE d.contact_id = OLD.id
          AND d.team_id IS NOT NULL
          AND d.team_id IS DISTINCT FROM NEW.team_id
      ) OR EXISTS (
        SELECT 1 FROM public.broadcast_recipients AS br
        JOIN public.broadcasts AS b ON b.id = br.broadcast_id
        WHERE br.contact_id = OLD.id
          AND b.team_id IS NOT NULL
          AND b.team_id IS DISTINCT FROM NEW.team_id
      ) OR EXISTS (
        SELECT 1 FROM public.flow_runs AS r
        JOIN public.flows AS f ON f.id = r.flow_id
        WHERE r.contact_id = OLD.id
          AND f.team_id IS NOT NULL
          AND f.team_id IS DISTINCT FROM NEW.team_id
      ) OR EXISTS (
        SELECT 1 FROM public.automation_logs AS l
        JOIN public.automations AS a ON a.id = l.automation_id
        WHERE l.contact_id = OLD.id
          AND a.team_id IS NOT NULL
          AND a.team_id IS DISTINCT FROM NEW.team_id
      ) OR EXISTS (
        SELECT 1 FROM public.automation_pending_executions AS q
        JOIN public.automations AS a ON a.id = q.automation_id
        WHERE q.contact_id = OLD.id
          AND a.team_id IS NOT NULL
          AND a.team_id IS DISTINCT FROM NEW.team_id
      ) OR EXISTS (
        SELECT 1 FROM public.notifications AS n
        WHERE n.contact_id = OLD.id
          AND NOT EXISTS (
            SELECT 1 FROM public.profiles AS p
            WHERE p.user_id = n.user_id
              AND p.is_active
              AND NOT p.force_password_change
              AND (
                p.carrybee_role = 'super_admin'
                OR EXISTS (
                  SELECT 1 FROM public.team_members AS tm
                  WHERE tm.team_id = NEW.team_id
                    AND tm.user_id = p.user_id
                )
              )
          )
      ) THEN
        RAISE EXCEPTION 'contact team change would cross-link existing child rows'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

  ELSIF TG_TABLE_NAME = 'conversations' THEN
    SELECT c.team_id, c.account_id INTO v_team_a, v_account_a
    FROM public.contacts AS c
    WHERE c.id = NEW.contact_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'conversation requires an existing contact'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.account_id IS DISTINCT FROM v_account_a THEN
      RAISE EXCEPTION 'conversation account_id must match its contact'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.team_id IS NOT NULL AND v_team_a IS NOT NULL
       AND NEW.team_id IS DISTINCT FROM v_team_a THEN
      RAISE EXCEPTION 'conversation team_id must match its contact team_id'
        USING ERRCODE = 'check_violation';
    END IF;

    v_effective_team_id := COALESCE(NEW.team_id, v_team_a);
    -- Legacy clients may omit both team IDs. Keep their old same-account
    -- assignment behavior only in that case; an explicit team uses the live
    -- team_members roster and never account_role as an access grant.
    IF NEW.assigned_agent_id IS NOT NULL
       AND NOT EXISTS (
         SELECT 1
         FROM public.profiles AS p
         WHERE p.user_id = NEW.assigned_agent_id
           AND p.is_active
           AND NOT p.force_password_change
           AND (
             (v_effective_team_id IS NULL AND p.account_id = v_account_a)
             OR (v_effective_team_id IS NOT NULL AND (
               p.carrybee_role = 'super_admin'
               OR EXISTS (
                 SELECT 1 FROM public.team_members AS tm
                 WHERE tm.team_id = v_effective_team_id
                   AND tm.user_id = p.user_id
                   AND tm.role_in_team IN ('team_lead', 'member')
               )
             ))
           )
       ) THEN
      RAISE EXCEPTION 'assigned agent must be active and belong to the conversation team (or legacy account when team_id is null)'
        USING ERRCODE = 'check_violation';
    END IF;

    IF TG_OP = 'UPDATE' AND OLD.contact_id IS DISTINCT FROM NEW.contact_id
       AND (
         EXISTS (
           SELECT 1 FROM public.deals AS d
           WHERE d.conversation_id = OLD.id
             AND d.contact_id IS DISTINCT FROM NEW.contact_id
         ) OR EXISTS (
           SELECT 1 FROM public.flow_runs AS r
           WHERE r.conversation_id = OLD.id
             AND r.contact_id IS DISTINCT FROM NEW.contact_id
         )
       ) THEN
      RAISE EXCEPTION 'conversation contact change would orphan deal or flow-run children'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'pipelines' THEN
    IF TG_OP = 'UPDATE' AND OLD.team_id IS DISTINCT FROM NEW.team_id
       AND EXISTS (
         SELECT 1 FROM public.deals AS d
         WHERE d.pipeline_id = OLD.id
           AND (
             (d.team_id IS NOT NULL
              AND d.team_id IS DISTINCT FROM NEW.team_id)
             OR EXISTS (
               SELECT 1 FROM public.contacts AS c
               WHERE c.id = d.contact_id
                 AND c.team_id IS NOT NULL
                 AND c.team_id IS DISTINCT FROM NEW.team_id
             )
             OR EXISTS (
               SELECT 1 FROM public.conversations AS c
               WHERE c.id = d.conversation_id
                 AND c.team_id IS NOT NULL
                 AND c.team_id IS DISTINCT FROM NEW.team_id
             )
           )
       ) THEN
      RAISE EXCEPTION 'pipeline team change would cross-link existing deals'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'deals' THEN
    SELECT p.team_id, p.account_id INTO v_team_a, v_account_a
    FROM public.pipelines AS p
    WHERE p.id = NEW.pipeline_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'deal requires an existing pipeline'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.team_id IS NOT NULL AND v_team_a IS NOT NULL
       AND NEW.team_id IS DISTINCT FROM v_team_a THEN
      RAISE EXCEPTION 'deal team_id must match its pipeline team_id'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.account_id IS DISTINCT FROM v_account_a THEN
      RAISE EXCEPTION 'deal account_id must match its pipeline account_id'
        USING ERRCODE = 'check_violation';
    END IF;
    v_effective_team_id := COALESCE(NEW.team_id, v_team_a);

    SELECT s.pipeline_id, p.team_id, p.account_id
      INTO v_parent_id, v_team_b, v_account_b
    FROM public.pipeline_stages AS s
    JOIN public.pipelines AS p ON p.id = s.pipeline_id
    WHERE s.id = NEW.stage_id;
    IF NOT FOUND OR v_parent_id IS DISTINCT FROM NEW.pipeline_id
       OR v_account_b IS DISTINCT FROM v_account_a
       OR (v_effective_team_id IS NOT NULL AND v_team_b IS NOT NULL
           AND v_team_b IS DISTINCT FROM v_effective_team_id) THEN
      RAISE EXCEPTION 'deal stage must belong to its pipeline and the same team/account'
        USING ERRCODE = 'check_violation';
    END IF;
    v_effective_team_id := COALESCE(v_effective_team_id, v_team_b);

    SELECT c.team_id, c.account_id INTO v_team_b, v_account_b
    FROM public.contacts AS c
    WHERE c.id = NEW.contact_id;
    IF NOT FOUND OR v_account_b IS DISTINCT FROM v_account_a
       OR (v_effective_team_id IS NOT NULL AND v_team_b IS NOT NULL
           AND v_team_b IS DISTINCT FROM v_effective_team_id) THEN
      RAISE EXCEPTION 'deal contact must belong to its pipeline team/account'
        USING ERRCODE = 'check_violation';
    END IF;
    v_effective_team_id := COALESCE(v_effective_team_id, v_team_b);

    IF NEW.conversation_id IS NOT NULL THEN
      SELECT c.team_id, c.account_id, c.contact_id
        INTO v_team_b, v_account_b, v_parent_contact_id
      FROM public.conversations AS c
      WHERE c.id = NEW.conversation_id;
      IF NOT FOUND OR v_account_b IS DISTINCT FROM v_account_a
         OR v_parent_contact_id IS DISTINCT FROM NEW.contact_id
         OR (v_effective_team_id IS NOT NULL AND v_team_b IS NOT NULL
             AND v_team_b IS DISTINCT FROM v_effective_team_id) THEN
        RAISE EXCEPTION 'deal conversation must match its contact and pipeline team/account'
          USING ERRCODE = 'check_violation';
      END IF;
      v_effective_team_id := COALESCE(v_effective_team_id, v_team_b);
    END IF;

    -- Older deal writers may omit every team_id; preserve the legacy
    -- same-account assignee boundary only when no explicit team can be derived.
    IF NEW.assigned_to IS NOT NULL
       AND NOT EXISTS (
         SELECT 1
         FROM public.profiles AS p
         WHERE p.id = NEW.assigned_to
           AND p.is_active
           AND NOT p.force_password_change
           AND (
             (v_effective_team_id IS NULL AND p.account_id = v_account_a)
             OR (v_effective_team_id IS NOT NULL AND (
               p.carrybee_role = 'super_admin'
               OR EXISTS (
                 SELECT 1 FROM public.team_members AS tm
                 WHERE tm.team_id = v_effective_team_id
                   AND tm.user_id = p.user_id
                   AND tm.role_in_team IN ('team_lead', 'member')
               )
             ))
           )
       ) THEN
      RAISE EXCEPTION 'deal assignee must be active and belong to the deal team (or legacy account when team_id is null)'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'pipeline_stages' THEN
    SELECT p.team_id, p.account_id INTO v_team_a, v_account_a
    FROM public.pipelines AS p
    WHERE p.id = NEW.pipeline_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'pipeline stage requires an existing pipeline'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF TG_OP = 'UPDATE' AND OLD.pipeline_id IS DISTINCT FROM NEW.pipeline_id
       AND EXISTS (
         SELECT 1
         FROM public.deals AS d
         WHERE d.stage_id = OLD.id
           AND (d.pipeline_id IS DISTINCT FROM NEW.pipeline_id
                OR d.team_id IS DISTINCT FROM v_team_a
                OR d.account_id IS DISTINCT FROM v_account_a)
       ) THEN
      RAISE EXCEPTION 'pipeline stage move would make existing deals inconsistent'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'tags' THEN
    IF TG_OP = 'UPDATE' AND OLD.team_id IS DISTINCT FROM NEW.team_id
       AND EXISTS (
         SELECT 1
         FROM public.contact_tags AS ct
         JOIN public.contacts AS c ON c.id = ct.contact_id
         WHERE ct.tag_id = OLD.id
           AND c.team_id IS NOT NULL
           AND c.team_id IS DISTINCT FROM NEW.team_id
       ) THEN
      RAISE EXCEPTION 'tag team change would cross-link existing contacts'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'custom_fields' THEN
    IF TG_OP = 'UPDATE' AND OLD.team_id IS DISTINCT FROM NEW.team_id
       AND EXISTS (
         SELECT 1
         FROM public.contact_custom_values AS cv
         JOIN public.contacts AS c ON c.id = cv.contact_id
         WHERE cv.custom_field_id = OLD.id
           AND c.team_id IS NOT NULL
           AND c.team_id IS DISTINCT FROM NEW.team_id
       ) THEN
      RAISE EXCEPTION 'custom field team change would cross-link existing contacts'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'contact_tags' THEN
    SELECT c.team_id, c.account_id INTO v_team_a, v_account_a
    FROM public.contacts AS c WHERE c.id = NEW.contact_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'contact tag requires an existing contact'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    SELECT t.team_id, t.account_id INTO v_team_b, v_account_b
    FROM public.tags AS t WHERE t.id = NEW.tag_id;
    IF NOT FOUND OR v_account_a IS DISTINCT FROM v_account_b
       OR (v_team_a IS NOT NULL AND v_team_b IS NOT NULL
           AND v_team_a IS DISTINCT FROM v_team_b) THEN
      RAISE EXCEPTION 'contact and tag must belong to the same team/account'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'contact_custom_values' THEN
    SELECT c.team_id, c.account_id INTO v_team_a, v_account_a
    FROM public.contacts AS c WHERE c.id = NEW.contact_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'custom value requires an existing contact'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    SELECT f.team_id, f.account_id INTO v_team_b, v_account_b
    FROM public.custom_fields AS f WHERE f.id = NEW.custom_field_id;
    IF NOT FOUND OR v_account_a IS DISTINCT FROM v_account_b
       OR (v_team_a IS NOT NULL AND v_team_b IS NOT NULL
           AND v_team_a IS DISTINCT FROM v_team_b) THEN
      RAISE EXCEPTION 'contact and custom field must belong to the same team/account'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'contact_notes' THEN
    SELECT c.account_id INTO v_account_a
    FROM public.contacts AS c WHERE c.id = NEW.contact_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'contact note requires an existing contact'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.account_id IS DISTINCT FROM v_account_a THEN
      RAISE EXCEPTION 'contact note account_id must match its contact'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'broadcasts' THEN
    IF TG_OP = 'UPDATE' AND OLD.team_id IS DISTINCT FROM NEW.team_id
       AND EXISTS (
         SELECT 1
         FROM public.broadcast_recipients AS br
         JOIN public.contacts AS c ON c.id = br.contact_id
         WHERE br.broadcast_id = OLD.id
           AND c.team_id IS NOT NULL
           AND c.team_id IS DISTINCT FROM NEW.team_id
       ) THEN
      RAISE EXCEPTION 'broadcast team change would cross-link existing recipients'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'broadcast_recipients' THEN
    SELECT b.team_id, b.account_id INTO v_team_a, v_account_a
    FROM public.broadcasts AS b WHERE b.id = NEW.broadcast_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'broadcast recipient requires an existing broadcast'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    SELECT c.team_id, c.account_id INTO v_team_b, v_account_b
    FROM public.contacts AS c WHERE c.id = NEW.contact_id;
    IF NOT FOUND OR v_account_a IS DISTINCT FROM v_account_b
       OR (v_team_a IS NOT NULL AND v_team_b IS NOT NULL
           AND v_team_a IS DISTINCT FROM v_team_b) THEN
      RAISE EXCEPTION 'broadcast and recipient contact must share a team/account when assigned'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'messages' THEN
    SELECT c.team_id, c.contact_id, c.account_id
      INTO v_team_a, v_parent_contact_id, v_account_a
    FROM public.conversations AS c WHERE c.id = NEW.conversation_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'message requires an existing conversation'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_team_a IS NULL AND v_parent_contact_id IS NOT NULL THEN
      SELECT c.team_id INTO v_team_a
      FROM public.contacts AS c WHERE c.id = v_parent_contact_id;
    END IF;
    IF NEW.reply_to_message_id IS NOT NULL THEN
      SELECT m.conversation_id INTO v_parent_conversation_id
      FROM public.messages AS m WHERE m.id = NEW.reply_to_message_id;
      IF NOT FOUND OR v_parent_conversation_id IS DISTINCT FROM NEW.conversation_id THEN
        RAISE EXCEPTION 'reply target must belong to the same conversation'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    -- Legacy messages without a known team retain same-account sender
    -- validation; once a team exists, only active team workers are accepted.
    IF NEW.sender_type = 'agent' AND NEW.sender_id IS NOT NULL
       AND NOT EXISTS (
         SELECT 1 FROM public.profiles AS p
         WHERE p.user_id = NEW.sender_id
           AND p.is_active AND NOT p.force_password_change
           AND (
             (v_team_a IS NULL AND p.account_id = v_account_a)
             OR (v_team_a IS NOT NULL AND (
               p.carrybee_role = 'super_admin'
               OR EXISTS (
                 SELECT 1 FROM public.team_members AS tm
                 WHERE tm.team_id = v_team_a
                   AND tm.user_id = p.user_id
                   AND tm.role_in_team IN ('team_lead', 'member')
               )
             ))
           )
       ) THEN
      RAISE EXCEPTION 'agent message sender must be active and belong to the conversation team (or legacy account when team_id is null)'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'message_reactions' THEN
    SELECT m.conversation_id INTO v_parent_conversation_id
    FROM public.messages AS m WHERE m.id = NEW.message_id;
    IF NOT FOUND OR v_parent_conversation_id IS DISTINCT FROM NEW.conversation_id THEN
      RAISE EXCEPTION 'reaction message and conversation must match'
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT c.team_id, c.contact_id, c.account_id
      INTO v_team_a, v_parent_contact_id, v_account_a
    FROM public.conversations AS c WHERE c.id = NEW.conversation_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'reaction requires an existing conversation'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_team_a IS NULL AND v_parent_contact_id IS NOT NULL THEN
      SELECT c.team_id INTO v_team_a
      FROM public.contacts AS c WHERE c.id = v_parent_contact_id;
    END IF;
    IF NEW.actor_type = 'agent' AND NEW.actor_id IS NOT NULL
       AND NOT EXISTS (
         SELECT 1 FROM public.profiles AS p
         WHERE p.user_id = NEW.actor_id
           AND p.is_active AND NOT p.force_password_change
           AND (
             (v_team_a IS NULL AND p.account_id = v_account_a)
             OR (v_team_a IS NOT NULL AND (
               p.carrybee_role = 'super_admin'
               OR EXISTS (
                 SELECT 1 FROM public.team_members AS tm
                 WHERE tm.team_id = v_team_a
                   AND tm.user_id = p.user_id
                   AND tm.role_in_team IN ('team_lead', 'member')
               )
             ))
           )
       ) THEN
      RAISE EXCEPTION 'agent reaction actor must be active and belong to the conversation team (or legacy account when team_id is null)'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'flow_nodes' THEN
    PERFORM 1 FROM public.flows AS f WHERE f.id = NEW.flow_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'flow node requires an existing flow'
        USING ERRCODE = 'foreign_key_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'flow_runs' THEN
    SELECT f.team_id, f.account_id INTO v_team_a, v_account_a
    FROM public.flows AS f WHERE f.id = NEW.flow_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'flow run requires an existing flow'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.account_id IS DISTINCT FROM v_account_a THEN
      RAISE EXCEPTION 'flow run account_id must match its flow'
        USING ERRCODE = 'check_violation';
    END IF;
    v_effective_team_id := v_team_a;
    IF NEW.contact_id IS NOT NULL THEN
      SELECT c.team_id, c.account_id INTO v_team_b, v_account_b
      FROM public.contacts AS c WHERE c.id = NEW.contact_id;
      IF NOT FOUND OR v_account_b IS DISTINCT FROM v_account_a
         OR (v_effective_team_id IS NOT NULL AND v_team_b IS NOT NULL
             AND v_team_b IS DISTINCT FROM v_effective_team_id) THEN
        RAISE EXCEPTION 'flow run contact must belong to its flow team/account'
          USING ERRCODE = 'check_violation';
      END IF;
      v_effective_team_id := COALESCE(v_effective_team_id, v_team_b);
    END IF;
    IF NEW.conversation_id IS NOT NULL THEN
      SELECT c.team_id, c.account_id, c.contact_id
        INTO v_team_b, v_account_b, v_parent_contact_id
      FROM public.conversations AS c WHERE c.id = NEW.conversation_id;
      IF NOT FOUND OR v_account_b IS DISTINCT FROM v_account_a
         OR (v_effective_team_id IS NOT NULL AND v_team_b IS NOT NULL
             AND v_team_b IS DISTINCT FROM v_effective_team_id)
         OR (NEW.contact_id IS NOT NULL AND v_parent_contact_id IS DISTINCT FROM NEW.contact_id) THEN
        RAISE EXCEPTION 'flow run conversation/contact must match the flow team/account'
          USING ERRCODE = 'check_violation';
      END IF;
      v_effective_team_id := COALESCE(v_effective_team_id, v_team_b);
    END IF;
    IF NEW.last_prompt_message_id IS NOT NULL THEN
      SELECT m.conversation_id INTO v_parent_conversation_id
      FROM public.messages AS m WHERE m.id = NEW.last_prompt_message_id;
      IF NOT FOUND OR NEW.conversation_id IS NULL
         OR v_parent_conversation_id IS DISTINCT FROM NEW.conversation_id THEN
        RAISE EXCEPTION 'flow run prompt message must belong to its conversation'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

  ELSIF TG_TABLE_NAME = 'flow_run_events' THEN
    PERFORM 1 FROM public.flow_runs AS r WHERE r.id = NEW.flow_run_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'flow event requires an existing run'
        USING ERRCODE = 'foreign_key_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'automation_steps' THEN
    PERFORM 1 FROM public.automations AS a WHERE a.id = NEW.automation_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'automation step requires an existing automation'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.parent_step_id IS NOT NULL THEN
      SELECT s.automation_id INTO v_parent_automation_id
      FROM public.automation_steps AS s WHERE s.id = NEW.parent_step_id;
      IF NOT FOUND OR v_parent_automation_id IS DISTINCT FROM NEW.automation_id THEN
        RAISE EXCEPTION 'parent automation step must belong to the same automation'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

  ELSIF TG_TABLE_NAME = 'automations' THEN
    IF TG_OP = 'UPDATE' AND OLD.team_id IS DISTINCT FROM NEW.team_id
       AND (
         EXISTS (
           SELECT 1 FROM public.automation_logs AS l
           JOIN public.contacts AS c ON c.id = l.contact_id
           WHERE l.automation_id = OLD.id
             AND c.team_id IS NOT NULL
             AND c.team_id IS DISTINCT FROM NEW.team_id
         ) OR EXISTS (
           SELECT 1 FROM public.automation_pending_executions AS q
           JOIN public.contacts AS c ON c.id = q.contact_id
           WHERE q.automation_id = OLD.id
             AND c.team_id IS NOT NULL
             AND c.team_id IS DISTINCT FROM NEW.team_id
         )
       ) THEN
      RAISE EXCEPTION 'automation team change would cross-link existing execution children'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'automation_logs' THEN
    SELECT a.team_id, a.account_id INTO v_team_a, v_account_a
    FROM public.automations AS a WHERE a.id = NEW.automation_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'automation log requires an existing automation'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.account_id IS DISTINCT FROM v_account_a THEN
      RAISE EXCEPTION 'automation log account_id must match its automation'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.contact_id IS NOT NULL THEN
      SELECT c.team_id, c.account_id INTO v_team_b, v_account_b
      FROM public.contacts AS c WHERE c.id = NEW.contact_id;
      IF NOT FOUND OR v_account_b IS DISTINCT FROM v_account_a
         OR (v_team_a IS NOT NULL AND v_team_b IS NOT NULL
             AND v_team_b IS DISTINCT FROM v_team_a) THEN
        RAISE EXCEPTION 'automation log contact must belong to its automation team/account'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

  ELSIF TG_TABLE_NAME = 'automation_pending_executions' THEN
    SELECT a.team_id, a.account_id INTO v_team_a, v_account_a
    FROM public.automations AS a WHERE a.id = NEW.automation_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'pending execution requires an existing automation'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.account_id IS DISTINCT FROM v_account_a THEN
      RAISE EXCEPTION 'pending execution account_id must match its automation'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.contact_id IS NOT NULL THEN
      SELECT c.team_id, c.account_id INTO v_team_b, v_account_b
      FROM public.contacts AS c WHERE c.id = NEW.contact_id;
      IF NOT FOUND OR v_account_b IS DISTINCT FROM v_account_a
         OR (v_team_a IS NOT NULL AND v_team_b IS NOT NULL
             AND v_team_b IS DISTINCT FROM v_team_a) THEN
        RAISE EXCEPTION 'pending execution contact must belong to its automation team/account'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF NEW.log_id IS NOT NULL THEN
      SELECT l.automation_id INTO v_parent_automation_id
      FROM public.automation_logs AS l WHERE l.id = NEW.log_id;
      IF NOT FOUND OR v_parent_automation_id IS DISTINCT FROM NEW.automation_id THEN
        RAISE EXCEPTION 'pending execution log must belong to the same automation'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF NEW.parent_step_id IS NOT NULL THEN
      SELECT s.automation_id INTO v_parent_automation_id
      FROM public.automation_steps AS s WHERE s.id = NEW.parent_step_id;
      IF NOT FOUND OR v_parent_automation_id IS DISTINCT FROM NEW.automation_id THEN
        RAISE EXCEPTION 'pending execution parent step must belong to the same automation'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF NEW.parked_step_id IS NOT NULL THEN
      SELECT s.automation_id INTO v_parent_automation_id
      FROM public.automation_steps AS s WHERE s.id = NEW.parked_step_id;
      IF NOT FOUND OR v_parent_automation_id IS DISTINCT FROM NEW.automation_id THEN
        RAISE EXCEPTION 'pending execution parked step must belong to the same automation'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

  ELSIF TG_TABLE_NAME = 'flows' THEN
    IF TG_OP = 'UPDATE' AND OLD.team_id IS DISTINCT FROM NEW.team_id
       AND EXISTS (
         SELECT 1
         FROM public.flow_runs AS r
         LEFT JOIN public.contacts AS c ON c.id = r.contact_id
         LEFT JOIN public.conversations AS v ON v.id = r.conversation_id
         WHERE r.flow_id = OLD.id
           AND ((r.contact_id IS NOT NULL AND c.team_id IS NOT NULL
                 AND c.team_id IS DISTINCT FROM NEW.team_id)
             OR (r.conversation_id IS NOT NULL AND v.team_id IS NOT NULL
                 AND v.team_id IS DISTINCT FROM NEW.team_id))
       ) THEN
      RAISE EXCEPTION 'flow team change would cross-link existing runtime rows'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF TG_TABLE_NAME = 'notifications' THEN
    v_team_a := NULL;
    v_account_a := NULL;
    v_parent_contact_id := NULL;
    IF NEW.conversation_id IS NOT NULL THEN
      SELECT c.team_id, c.account_id, c.contact_id
        INTO v_team_a, v_account_a, v_parent_contact_id
      FROM public.conversations AS c WHERE c.id = NEW.conversation_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'notification requires an existing conversation'
          USING ERRCODE = 'foreign_key_violation';
      END IF;
      IF NEW.contact_id IS NOT NULL
         AND NEW.contact_id IS DISTINCT FROM v_parent_contact_id THEN
        RAISE EXCEPTION 'notification contact must match its conversation contact'
          USING ERRCODE = 'check_violation';
      END IF;
      -- During the nullable-column rollout, an older application instance
      -- may have created a conversation without team_id. Its contact team is
      -- the fallback when present; if both team IDs are still null, preserve
      -- the legacy same-account recipient boundary until the client rollout.
      IF v_team_a IS NULL AND v_parent_contact_id IS NOT NULL THEN
        SELECT c.team_id INTO v_team_a
        FROM public.contacts AS c WHERE c.id = v_parent_contact_id;
      END IF;
    ELSIF NEW.contact_id IS NOT NULL THEN
      SELECT c.team_id, c.account_id INTO v_team_a, v_account_a
      FROM public.contacts AS c WHERE c.id = NEW.contact_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'notification requires an existing contact'
          USING ERRCODE = 'foreign_key_violation';
      END IF;
    ELSE
      RAISE EXCEPTION 'CRM notification must reference a contact or conversation'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.account_id IS DISTINCT FROM v_account_a THEN
      RAISE EXCEPTION 'notification account_id must match its CRM parent'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.profiles AS p
      WHERE p.user_id = NEW.user_id
        AND p.is_active AND NOT p.force_password_change
        AND (
          p.carrybee_role = 'super_admin'
          OR (v_team_a IS NULL AND p.account_id = v_account_a)
          OR (v_team_a IS NOT NULL AND EXISTS (
            SELECT 1 FROM public.team_members AS tm
            WHERE tm.team_id = v_team_a
              AND tm.user_id = p.user_id
          ))
        )
    ) THEN
      RAISE EXCEPTION 'notification recipient must be active and belong to the CRM parent team (or legacy account when team_id is null)'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
ALTER FUNCTION public.phase2_enforce_relationship_consistency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.phase2_enforce_relationship_consistency()
  FROM PUBLIC, anon, authenticated, service_role;

-- Replace the account-only assignment trigger from migration 055. Its old
-- behavior silently cleared invalid assignments and treated shared account
-- membership as team membership; the integrity trigger above rejects that.
DROP TRIGGER IF EXISTS enforce_conversation_assignee_membership ON public.conversations;
DROP TRIGGER IF EXISTS phase2_legacy_account_mapping_guard ON public.teams;
CREATE TRIGGER phase2_legacy_account_mapping_guard
  BEFORE INSERT OR UPDATE OF legacy_account_id OR DELETE ON public.teams
  FOR EACH ROW EXECUTE FUNCTION public.phase2_enforce_relationship_consistency();

DO $$
DECLARE
  v_table TEXT;
  v_tables TEXT[] := ARRAY[
    'contacts', 'conversations', 'pipelines', 'deals', 'tags',
    'custom_fields', 'broadcasts', 'automations', 'flows',
    'quick_replies', 'webhook_endpoints', 'contact_tags',
    'contact_custom_values', 'contact_notes', 'messages',
    'message_reactions', 'pipeline_stages', 'broadcast_recipients',
    'automation_steps', 'automation_logs', 'automation_pending_executions',
    'flow_nodes', 'flow_runs', 'flow_run_events', 'notifications'
  ];
BEGIN
  FOREACH v_table IN ARRAY v_tables LOOP
    EXECUTE format(
      'DROP TRIGGER IF EXISTS phase2_team_relationship_guard ON public.%I',
      v_table
    );
    EXECUTE format(
      'CREATE TRIGGER phase2_team_relationship_guard '
      'BEFORE INSERT OR UPDATE ON public.%I '
      'FOR EACH ROW EXECUTE FUNCTION public.phase2_enforce_relationship_consistency()',
      v_table
    );
  END LOOP;
END;
$$;

-- Existing data must already obey all parent/child and legacy-account
-- relationships before the new guards become authoritative for future writes.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.conversations AS c
    JOIN public.contacts AS ct ON ct.id = c.contact_id
    WHERE c.team_id IS DISTINCT FROM ct.team_id
       OR c.account_id IS DISTINCT FROM ct.account_id
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found inconsistent conversation/contact ownership'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.deals AS d
    JOIN public.contacts AS ct ON ct.id = d.contact_id
    JOIN public.pipelines AS p ON p.id = d.pipeline_id
    JOIN public.pipeline_stages AS s ON s.id = d.stage_id
    JOIN public.pipelines AS sp ON sp.id = s.pipeline_id
    LEFT JOIN public.conversations AS c ON c.id = d.conversation_id
    WHERE d.team_id IS DISTINCT FROM ct.team_id
       OR d.team_id IS DISTINCT FROM p.team_id
       OR d.team_id IS DISTINCT FROM sp.team_id
       OR d.pipeline_id IS DISTINCT FROM s.pipeline_id
       OR d.account_id IS DISTINCT FROM ct.account_id
       OR d.account_id IS DISTINCT FROM p.account_id
       OR d.account_id IS DISTINCT FROM sp.account_id
       OR (d.conversation_id IS NOT NULL AND (
            d.team_id IS DISTINCT FROM c.team_id
            OR d.account_id IS DISTINCT FROM c.account_id
            OR d.contact_id IS DISTINCT FROM c.contact_id
          ))
       OR (d.assigned_to IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM public.profiles AS assigned
            WHERE assigned.id = d.assigned_to
              AND assigned.is_active AND NOT assigned.force_password_change
              AND (assigned.carrybee_role = 'super_admin'
                   OR EXISTS (
                     SELECT 1 FROM public.team_members AS tm
                     WHERE tm.team_id = d.team_id
                       AND tm.user_id = assigned.user_id
                       AND tm.role_in_team IN ('team_lead', 'member')
                   ))
          ))
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found inconsistent deal/pipeline/contact/stage ownership'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.contact_tags AS ct
    JOIN public.contacts AS c ON c.id = ct.contact_id
    JOIN public.tags AS t ON t.id = ct.tag_id
    WHERE c.team_id IS DISTINCT FROM t.team_id
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found cross-team contact/tag links'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.contact_custom_values AS cv
    JOIN public.contacts AS c ON c.id = cv.contact_id
    JOIN public.custom_fields AS f ON f.id = cv.custom_field_id
    WHERE c.team_id IS DISTINCT FROM f.team_id
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found cross-team contact/custom-field links'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.contact_notes AS n
    JOIN public.contacts AS c ON c.id = n.contact_id
    WHERE n.account_id IS DISTINCT FROM c.account_id
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found contact notes with a different parent account'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.broadcast_recipients AS br
    JOIN public.broadcasts AS b ON b.id = br.broadcast_id
    JOIN public.contacts AS c ON c.id = br.contact_id
    WHERE b.team_id IS DISTINCT FROM c.team_id
       OR b.account_id IS DISTINCT FROM c.account_id
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found cross-team/account broadcast recipients'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.messages AS m
    JOIN public.conversations AS c ON c.id = m.conversation_id
    LEFT JOIN public.messages AS reply ON reply.id = m.reply_to_message_id
    WHERE m.reply_to_message_id IS NOT NULL
      AND reply.conversation_id IS DISTINCT FROM c.id
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found a message reply pointing outside its conversation'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.message_reactions AS r
    JOIN public.messages AS m ON m.id = r.message_id
    WHERE r.conversation_id IS DISTINCT FROM m.conversation_id
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found reactions linked to a different conversation'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.automation_steps AS child
    JOIN public.automation_steps AS parent ON parent.id = child.parent_step_id
    WHERE child.automation_id IS DISTINCT FROM parent.automation_id
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found automation steps with a cross-automation parent'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.automation_logs AS l
    JOIN public.automations AS a ON a.id = l.automation_id
    LEFT JOIN public.contacts AS c ON c.id = l.contact_id
    WHERE l.account_id IS DISTINCT FROM a.account_id
       OR (l.contact_id IS NOT NULL AND (
            a.team_id IS DISTINCT FROM c.team_id
            OR a.account_id IS DISTINCT FROM c.account_id
          ))
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found automation logs with inconsistent ownership'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.automation_pending_executions AS q
    JOIN public.automations AS a ON a.id = q.automation_id
    LEFT JOIN public.contacts AS c ON c.id = q.contact_id
    LEFT JOIN public.automation_logs AS l ON l.id = q.log_id
    LEFT JOIN public.automation_steps AS parent_step ON parent_step.id = q.parent_step_id
    LEFT JOIN public.automation_steps AS parked_step ON parked_step.id = q.parked_step_id
    WHERE q.account_id IS DISTINCT FROM a.account_id
       OR (q.contact_id IS NOT NULL AND (
            a.team_id IS DISTINCT FROM c.team_id
            OR a.account_id IS DISTINCT FROM c.account_id
          ))
       OR (q.log_id IS NOT NULL AND l.automation_id IS DISTINCT FROM q.automation_id)
       OR (q.parent_step_id IS NOT NULL AND parent_step.automation_id IS DISTINCT FROM q.automation_id)
       OR (q.parked_step_id IS NOT NULL AND parked_step.automation_id IS DISTINCT FROM q.automation_id)
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found pending automation rows with inconsistent ownership'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.flow_runs AS r
    JOIN public.flows AS f ON f.id = r.flow_id
    LEFT JOIN public.contacts AS c ON c.id = r.contact_id
    LEFT JOIN public.conversations AS v ON v.id = r.conversation_id
    LEFT JOIN public.messages AS m ON m.id = r.last_prompt_message_id
    WHERE r.account_id IS DISTINCT FROM f.account_id
       OR (r.contact_id IS NOT NULL AND (
            f.team_id IS DISTINCT FROM c.team_id
            OR f.account_id IS DISTINCT FROM c.account_id
          ))
       OR (r.conversation_id IS NOT NULL AND (
            f.team_id IS DISTINCT FROM v.team_id
            OR f.account_id IS DISTINCT FROM v.account_id
            OR (r.contact_id IS NOT NULL AND r.contact_id IS DISTINCT FROM v.contact_id)
          ))
       OR (r.last_prompt_message_id IS NOT NULL AND (
            r.conversation_id IS NULL OR m.conversation_id IS DISTINCT FROM r.conversation_id
          ))
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found flow runs with inconsistent flow/contact/conversation ownership'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.notifications AS n
    LEFT JOIN public.conversations AS v ON v.id = n.conversation_id
    LEFT JOIN public.contacts AS c ON c.id = n.contact_id
    WHERE (n.conversation_id IS NOT NULL AND (
            v.id IS NULL
            OR n.account_id IS DISTINCT FROM v.account_id
            OR (n.contact_id IS NOT NULL AND n.contact_id IS DISTINCT FROM v.contact_id)
          ))
       OR (n.conversation_id IS NULL AND n.contact_id IS NOT NULL AND (
            c.id IS NULL OR n.account_id IS DISTINCT FROM c.account_id
          ))
       OR (n.conversation_id IS NULL AND n.contact_id IS NULL)
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found notifications with inconsistent CRM parents'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.conversations AS c
    WHERE c.assigned_agent_id IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM public.profiles AS p
        WHERE p.user_id = c.assigned_agent_id
          AND p.is_active AND NOT p.force_password_change
          AND (p.carrybee_role = 'super_admin'
               OR EXISTS (
                 SELECT 1 FROM public.team_members AS tm
                 WHERE tm.team_id = c.team_id
                   AND tm.user_id = p.user_id
                   AND tm.role_in_team IN ('team_lead', 'member')
               ))
      )
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found a conversation assigned outside its active team'
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.notifications AS n
    WHERE NOT EXISTS (
      SELECT 1 FROM public.profiles AS p
      WHERE p.user_id = n.user_id
        AND p.is_active AND NOT p.force_password_change
        AND (p.carrybee_role = 'super_admin'
             OR EXISTS (
               SELECT 1
               FROM public.team_members AS tm
               JOIN public.conversations AS c ON c.id = n.conversation_id
               WHERE tm.team_id = c.team_id
                 AND tm.user_id = p.user_id
             )
             OR EXISTS (
               SELECT 1
               FROM public.team_members AS tm
               JOIN public.contacts AS c ON c.id = n.contact_id
               WHERE tm.team_id = c.team_id
                 AND tm.user_id = p.user_id
             ))
    )
  ) THEN
    RAISE EXCEPTION 'Phase 2 backfill found a notification recipient outside the active CRM team'
      USING ERRCODE = 'check_violation';
  END IF;
END;
$$;
