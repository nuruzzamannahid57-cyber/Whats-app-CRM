-- Post-migration assertions for the CI job in
-- `.github/workflows/migrations.yml`.
--
-- `supabase db reset` already fails on any statement Postgres rejects,
-- so this is not about syntax. It's about the quieter failure: a
-- migration that applies cleanly and does nothing. Every DDL statement
-- in this repo is guarded with IF NOT EXISTS / ON CONFLICT so the files
-- can be re-run safely, and that same guard turns a typo'd object name
-- into a silent no-op with a green checkmark.
--
-- Keep this thin. It is a smoke test for "did the migrations actually
-- build the schema", not a spec of it — asserting every column here
-- would just be the migrations restated in a second place, drifting.
DO $$
DECLARE
  v_table TEXT;
  v_helper TEXT;
  v_helper_oid REGPROCEDURE;
  v_trigger_count INTEGER;
  v_team_tables TEXT[] := ARRAY[
    'contacts', 'conversations', 'pipelines', 'deals', 'tags',
    'custom_fields', 'broadcasts', 'automations', 'flows',
    'quick_replies', 'webhook_endpoints'
  ];
  v_trigger_tables TEXT[] := ARRAY[
    'contacts', 'conversations', 'pipelines', 'deals', 'tags',
    'custom_fields', 'broadcasts', 'automations', 'flows',
    'quick_replies', 'webhook_endpoints', 'contact_tags',
    'contact_custom_values', 'contact_notes', 'messages',
    'message_reactions', 'pipeline_stages', 'broadcast_recipients',
    'automation_steps', 'automation_logs', 'automation_pending_executions',
    'flow_nodes', 'flow_runs', 'flow_run_events', 'notifications'
  ];
BEGIN
  -- The core tables, from 001.
  IF to_regclass('public.messages') IS NULL THEN
    RAISE EXCEPTION 'public.messages is missing — migrations did not apply';
  END IF;
  IF to_regclass('public.whatsapp_config') IS NULL THEN
    RAISE EXCEPTION 'public.whatsapp_config is missing — migrations did not apply';
  END IF;

  -- Supabase provides the storage schema; migrations 016/020/023 write
  -- to it. If it is absent the bucket migrations silently accomplish
  -- nothing, which is precisely the case a plain "no errors" run hides.
  IF to_regclass('storage.buckets') IS NULL THEN
    RAISE EXCEPTION
      'storage.buckets is missing — the storage schema was not available when the bucket migrations ran';
  END IF;

  -- Buckets are UPSERTed, so their absence means the INSERT never ran.
  IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'chat-media') THEN
    RAISE EXCEPTION 'the chat-media bucket row was not created (migration 023)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'flow-media') THEN
    RAISE EXCEPTION 'the flow-media bucket row was not created (migration 016)';
  END IF;

  -- Account scoping (017) is load-bearing for every RLS policy.
  IF to_regclass('public.accounts') IS NULL THEN
    RAISE EXCEPTION 'public.accounts is missing — migration 017 did not apply';
  END IF;

  -- The BSUID index (040) is the only thing stopping a username-only
  -- WhatsApp sender from forking a new contact per inbound message. A
  -- typo in its name would apply cleanly and guarantee nothing.
  IF to_regclass('public.idx_contacts_account_wa_user_id') IS NULL THEN
    RAISE EXCEPTION
      'idx_contacts_account_wa_user_id is missing — migration 040 did not apply';
  END IF;

  -- 041 repairs create_broadcast_with_recipients, which 037/038 shipped
  -- with an ambiguous bare `RETURNING id, contact_id` (SQLSTATE 42702 on
  -- first call — plpgsql resolves names at execution, not CREATE, so a
  -- plain replay can't catch it). Assert the qualified form is what's
  -- actually installed.
  IF pg_get_functiondef(
       'public.create_broadcast_with_recipients(uuid,uuid,text,text,text,integer,uuid[],jsonb)'::regprocedure
     ) NOT LIKE '%RETURNING id, broadcast_recipients.contact_id%' THEN
    RAISE EXCEPTION
      'create_broadcast_with_recipients still has the ambiguous RETURNING — migration 041 did not apply';
  END IF;

  IF to_regprocedure(
       'public.create_broadcast_with_recipients(uuid,uuid,text,text,text,integer,uuid[],jsonb[])'
     ) IS NOT NULL THEN
    RAISE EXCEPTION
      'the JSONB[] overload of create_broadcast_with_recipients still exists — migration 049 did not apply';
  END IF;

  -- The failure-reason columns (042) are only ever written by the
  -- status webhook, which uses an untyped update — a missing column
  -- there is a runtime PostgREST error on every failed send, not a
  -- compile error.
  IF (
    SELECT COUNT(*) FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'messages'
      AND column_name IN ('error_code', 'error_title', 'error_details')
  ) <> 3 THEN
    RAISE EXCEPTION
      'messages.error_code/error_title/error_details are missing — migration 042 did not apply';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects'
      AND cmd IN ('SELECT', 'ALL')
      AND (roles && ARRAY['public', 'anon']::name[])
      AND policyname NOT IN ('phase2_flow_media_browser_deny', 'phase2_chat_media_browser_deny')
      AND (qual LIKE '%avatars%' OR qual LIKE '%flow-media%' OR qual LIKE '%chat-media%')
  ) THEN
    RAISE EXCEPTION
      'a storage SELECT policy on avatars/flow-media/chat-media still applies to anon — migration 043 did not apply';
  END IF;
  -- Stage 3 intentionally removes the account/user-keyed flow/chat media
  -- read policies; their browser paths stay denied until Stage 4. The avatar
  -- policy is a separate self-only asset path and must remain scoped.
  IF (
    SELECT COUNT(*) FROM pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects' AND cmd = 'SELECT'
      AND roles = ARRAY['authenticated']::name[]
      AND policyname = 'Users can read their own avatar'
  ) <> 1 THEN
    RAISE EXCEPTION
      'the self-scoped avatar SELECT policy is missing — migration 043 did not apply';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(ARRAY[
      'public._bcast_bump(uuid,text,integer)',
      'public.recompute_broadcast_counts(uuid)',
      'public.claim_ai_reply_slot(uuid,integer)',
      'public.record_webhook_failure(uuid,integer)'
    ]::regprocedure[]) AS f(fn)
    WHERE has_function_privilege('anon', f.fn, 'EXECUTE')
       OR has_function_privilege('authenticated', f.fn, 'EXECUTE')
       OR NOT has_function_privilege('service_role', f.fn, 'EXECUTE')
  ) THEN
    RAISE EXCEPTION
      'an internal SECURITY DEFINER function is still executable by anon/authenticated — migration 044 did not apply';
  END IF;

  -- 045 widens the automation_pending_executions status CHECK. It is a
  -- DROP + ADD by name, so a wrong constraint name would leave the old
  -- CHECK in place and every "wait for reply" park would be rejected at
  -- runtime, not at migration time.
  IF pg_get_constraintdef(
       (SELECT oid FROM pg_constraint
        WHERE conname = 'automation_pending_executions_status_check')
     ) NOT LIKE '%awaiting_reply%' THEN
    RAISE EXCEPTION
      'automation_pending_executions_status_check does not allow awaiting_reply — migration 045 did not apply';
  END IF;
  IF to_regclass('public.idx_automation_pending_awaiting_reply') IS NULL THEN
    RAISE EXCEPTION
      'idx_automation_pending_awaiting_reply is missing — migration 045 did not apply';
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public'
      AND column_default LIKE '%uuid_generate_v%'
  ) THEN
    RAISE EXCEPTION
      'a public column default still calls uuid-ossp; use gen_random_uuid() so a fresh hosted db push does not hit 42883';
  END IF;

  IF to_regprocedure('public.dashboard_overview(integer,text)') IS NULL THEN
    RAISE EXCEPTION 'public.dashboard_overview(integer, text) is missing — migration 059 did not apply';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'messages_track_conversation_times') THEN
    RAISE EXCEPTION 'messages_track_conversation_times trigger is missing — migration 059 did not apply';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'conversations_stamp_closed_at')
     OR NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'deals_stamp_closed_at') THEN
    RAISE EXCEPTION 'closed_at triggers are missing — migration 059 did not apply';
  END IF;
  IF has_function_privilege('anon', 'public.dashboard_overview(integer,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon can execute dashboard_overview — migration 059 grants are wrong';
  END IF;

  -- CarryBee team foundation (061): verify RLS and private roster provisioning.
  IF to_regclass('public.teams') IS NULL
     OR to_regclass('public.team_members') IS NULL
     OR to_regclass('public.carrybee_user_provisions') IS NULL THEN
    RAISE EXCEPTION 'CarryBee team/provision tables are missing — migration 061 did not apply';
  END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.teams'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.team_members'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.carrybee_user_provisions'::regclass) THEN
    RAISE EXCEPTION 'RLS is disabled on a CarryBee foundation table';
  END IF;
  IF has_table_privilege('anon', 'public.carrybee_user_provisions', 'SELECT')
     OR has_table_privilege('authenticated', 'public.carrybee_user_provisions', 'SELECT') THEN
    RAISE EXCEPTION 'browser roles can read CarryBee pre-provision records';
  END IF;
  IF to_regclass('public.profiles_epid_unique_when_present') IS NULL THEN
    RAISE EXCEPTION 'profiles EPID unique index is missing — migration 061 did not apply';
  END IF;

  -- Phase 2 Stage 2: mapping, nullable owner columns/indexes, authorization
  -- helpers, and integrity triggers must be present before RLS is rewritten.
  IF NOT EXISTS (
    SELECT 1
    FROM pg_enum AS e
    JOIN pg_type AS t ON t.oid = e.enumtypid
    JOIN pg_namespace AS n ON n.oid = t.typnamespace
    WHERE n.nspname = 'public'
      AND t.typname = 'team_member_role'
      AND e.enumlabel = 'viewer'
  ) THEN
    RAISE EXCEPTION 'team_member_role.viewer is missing — migration 065 did not apply';
  END IF;

  IF NOT EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'teams'
         AND column_name = 'legacy_account_id' AND is_nullable = 'YES'
     ) OR NOT EXISTS (
       SELECT 1
       FROM pg_index AS i
       WHERE i.indexrelid = to_regclass('public.teams_legacy_account_id_key')
         AND i.indisunique AND i.indisvalid AND i.indisready
         AND pg_get_indexdef(i.indexrelid) LIKE '%(legacy_account_id)%'
     ) OR NOT EXISTS (
       SELECT 1
       FROM pg_constraint AS c
       WHERE c.conrelid = 'public.teams'::regclass
         AND c.confrelid = 'public.accounts'::regclass
         AND c.contype = 'f'
         AND c.confdeltype = 'r'
         AND cardinality(c.conkey) = 1
         AND c.conkey[1] = (
           SELECT a.attnum FROM pg_attribute AS a
           WHERE a.attrelid = 'public.teams'::regclass
             AND a.attname = 'legacy_account_id'
             AND NOT a.attisdropped
         )
     ) THEN
    RAISE EXCEPTION 'teams.legacy_account_id is missing, non-nullable, non-unique, or not protected by the account FK — migration 065 did not apply';
  END IF;

  FOREACH v_table IN ARRAY v_team_tables LOOP
    IF NOT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = v_table
        AND column_name = 'team_id' AND is_nullable = 'YES'
    ) THEN
      RAISE EXCEPTION 'public.% does not have a nullable team_id — migration 065 did not apply',
        v_table;
    END IF;
    IF to_regclass(format('public.idx_%s_team_id', v_table)) IS NULL THEN
      RAISE EXCEPTION 'public.% team_id index is missing — migration 065 did not apply',
        v_table;
    END IF;
    IF NOT EXISTS (
      SELECT 1
      FROM pg_constraint AS c
      JOIN pg_attribute AS a
        ON a.attrelid = c.conrelid
       AND a.attname = 'team_id'
       AND a.attnum = ANY (c.conkey)
      WHERE c.conrelid = format('public.%I', v_table)::regclass
        AND c.confrelid = 'public.teams'::regclass
        AND c.contype = 'f'
    ) THEN
      RAISE EXCEPTION 'public.% team_id foreign key to teams is missing — migration 065 did not apply',
        v_table;
    END IF;
  END LOOP;

  FOREACH v_helper IN ARRAY ARRAY[
    'is_active_user()',
    'is_super_admin()',
    'user_team_ids()',
    'team_role(uuid)',
    'can_read_team(uuid)',
    'can_work_team(uuid)',
    'can_manage_team_members(uuid)'
  ] LOOP
    v_helper_oid := to_regprocedure('public.' || v_helper);
    IF v_helper_oid IS NULL THEN
      RAISE EXCEPTION 'public.% is missing — migration 065 did not apply', v_helper;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM pg_proc AS p
      WHERE p.oid = v_helper_oid
        AND p.prosecdef
        AND p.provolatile = 's'
        AND p.proconfig @> ARRAY['search_path=public, pg_temp']::TEXT[]
    ) THEN
      RAISE EXCEPTION 'public.% is not stable SECURITY DEFINER with a fixed search_path',
        v_helper;
    END IF;
    IF has_function_privilege('anon', v_helper_oid, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('service_role', v_helper_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'public.% EXECUTE grants are not restricted to authenticated users',
        v_helper;
    END IF;
  END LOOP;

  v_helper_oid := to_regprocedure('public.phase2_enforce_relationship_consistency()');
  IF v_helper_oid IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM pg_proc AS p
       WHERE p.oid = v_helper_oid
         AND p.prosecdef
         AND p.proconfig @> ARRAY['search_path=public, pg_temp']::TEXT[]
     )
     OR has_function_privilege('anon', v_helper_oid, 'EXECUTE')
     OR has_function_privilege('authenticated', v_helper_oid, 'EXECUTE')
     OR has_function_privilege('service_role', v_helper_oid, 'EXECUTE') THEN
    RAISE EXCEPTION 'the Stage 2 relationship trigger function is missing or has an unsafe EXECUTE grant';
  END IF;

  SELECT count(DISTINCT t.tgrelid)::INTEGER INTO v_trigger_count
  FROM pg_trigger AS t
  WHERE t.tgfoid = v_helper_oid
    AND NOT t.tgisinternal
    AND t.tgenabled <> 'D'
    AND t.tgrelid <> 'public.teams'::regclass;
  IF v_trigger_count <> cardinality(v_trigger_tables) THEN
    RAISE EXCEPTION 'expected % enabled Stage 2 relationship triggers; found %',
      cardinality(v_trigger_tables), v_trigger_count;
  END IF;
  FOREACH v_table IN ARRAY v_trigger_tables LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_trigger AS t
      WHERE t.tgrelid = format('public.%I', v_table)::regclass
        AND t.tgfoid = v_helper_oid
        AND t.tgname = 'phase2_team_relationship_guard'
        AND NOT t.tgisinternal AND t.tgenabled <> 'D'
    ) THEN
      RAISE EXCEPTION 'public.% is missing its enabled Stage 2 relationship trigger',
        v_table;
    END IF;
  END LOOP;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger AS t
    WHERE t.tgrelid = 'public.teams'::regclass
      AND t.tgfoid = v_helper_oid
      AND t.tgname = 'phase2_legacy_account_mapping_guard'
      AND NOT t.tgisinternal AND t.tgenabled <> 'D'
      AND (t.tgtype & 2) = 2
      AND (t.tgtype & 4) = 4
      AND (t.tgtype & 8) = 8
      AND (t.tgtype & 16) = 16
  ) THEN
    RAISE EXCEPTION 'the immutable legacy-account insert/update/delete trigger is missing';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_trigger AS t
    WHERE t.tgrelid = 'public.conversations'::regclass
      AND t.tgname = 'enforce_conversation_assignee_membership'
      AND NOT t.tgisinternal
  ) THEN
    RAISE EXCEPTION 'the legacy account-only assignee trigger is still installed';
  END IF;
  IF to_regprocedure('public.guard_carrybee_legacy_account_move()') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM pg_trigger AS t
       WHERE t.tgrelid = 'public.profiles'::regclass
         AND t.tgname = 'carrybee_legacy_account_move_guard'
         AND t.tgenabled <> 'D'
         AND NOT t.tgisinternal
     ) THEN
    RAISE EXCEPTION 'migration 062 legacy account-move guard is missing or disabled';
  END IF;

  -- Phase 2 inventory contract: every application table named in
  -- docs/phase2-rls-plan.md must exist, have RLS enabled, and have at
  -- least one explicit policy. Service-only tables use false policies
  -- rather than relying on zero policies as an implicit denial.
  IF EXISTS (
    SELECT expected.table_name
    FROM unnest(ARRAY[
      'account_invitations',
      'accounts',
      'ai_configs',
      'ai_knowledge_chunks',
      'ai_knowledge_documents',
      'ai_usage_log',
      'api_keys',
      'automation_logs',
      'automation_pending_executions',
      'automation_steps',
      'automations',
      'broadcast_recipients',
      'broadcasts',
      'carrybee_user_provisions',
      'contact_custom_values',
      'contact_notes',
      'contact_tags',
      'contacts',
      'conversations',
      'custom_fields',
      'deals',
      'flow_nodes',
      'flow_run_events',
      'flow_runs',
      'flows',
      'member_presence',
      'message_reactions',
      'message_templates',
      'messages',
      'notifications',
      'pending_message_statuses',
      'pipeline_stages',
      'pipelines',
      'profiles',
      'quick_replies',
      'tags',
      'team_members',
      'teams',
      'webhook_endpoints',
      'whatsapp_config'
    ]::text[]) AS expected(table_name)
    LEFT JOIN pg_class c
      ON c.oid = to_regclass(format('public.%I', expected.table_name))
     AND c.relkind IN ('r', 'p')
    LEFT JOIN pg_namespace n
      ON n.oid = c.relnamespace
     AND n.nspname = 'public'
    WHERE c.oid IS NULL
       OR NOT c.relrowsecurity
       OR NOT EXISTS (
         SELECT 1 FROM pg_policy pol WHERE pol.polrelid = c.oid
       )
  ) THEN
    RAISE EXCEPTION
      'a public table in the Phase 2 inventory is missing, has RLS disabled, or has no policy';
  END IF;

  -- Stage 3 requires PostgreSQL's default function-body validator to remain
  -- enabled during the replay, not just while this assertion is evaluated.
  IF current_setting('check_function_bodies') <> 'on' THEN
    RAISE EXCEPTION 'check_function_bodies must remain ON for migration replay';
  END IF;

  -- Verify team RLS replaced the account policies rather than layering new
  -- permissive policies over them (PostgreSQL combines permissive policies OR-wise).
  IF EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = ANY (ARRAY[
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
      ]::TEXT[])
      AND (COALESCE(qual, '') || ' ' || COALESCE(with_check, ''))
          ILIKE '%is_account_member%'
  ) THEN
    RAISE EXCEPTION 'a legacy account-membership policy still authorizes a Phase 2 table';
  END IF;

  IF NOT EXISTS (
       SELECT 1 FROM pg_policies
       WHERE schemaname = 'public' AND tablename = 'contacts'
         AND policyname = 'phase2_team_read' AND cmd = 'SELECT'
         AND roles && ARRAY['authenticated']::name[]
         AND COALESCE(qual, '') ILIKE '%can_read_team%'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_policies
       WHERE schemaname = 'public' AND tablename = 'contacts'
         AND policyname = 'phase2_team_insert' AND cmd = 'INSERT'
         AND roles && ARRAY['authenticated']::name[]
         AND COALESCE(with_check, '') ILIKE '%can_work_team%'
     ) OR NOT EXISTS (
       SELECT 1 FROM pg_policies
       WHERE schemaname = 'public' AND tablename = 'webhook_endpoints'
         AND policyname = 'phase2_webhook_endpoint_insert' AND cmd = 'INSERT'
         AND COALESCE(with_check, '') ILIKE '%can_manage_team_members%'
     ) THEN
    RAISE EXCEPTION 'Stage 3 team read/write or webhook-admin policy is missing';
  END IF;

  -- The identity trigger keeps account/user fields audit-only while permitting
  -- multi-team access; it must be attached to every direct team-owned parent.
  v_helper_oid := to_regprocedure('public.phase2_guard_team_owned_identity()');
  IF v_helper_oid IS NULL OR NOT EXISTS (
       SELECT 1 FROM pg_proc AS p
       WHERE p.oid = v_helper_oid
         AND NOT p.prosecdef
         AND p.proconfig @> ARRAY['search_path=public, pg_temp']::TEXT[]
     ) OR has_function_privilege('anon', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('authenticated', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('service_role', v_helper_oid, 'EXECUTE') THEN
    RAISE EXCEPTION 'team-owned identity guard is missing, SECURITY DEFINER, or directly executable';
  END IF;
  SELECT count(DISTINCT t.tgrelid)::INTEGER INTO v_trigger_count
  FROM pg_trigger AS t
  WHERE t.tgfoid = v_helper_oid
    AND NOT t.tgisinternal AND t.tgenabled <> 'D';
  IF v_trigger_count <> cardinality(v_team_tables) THEN
    RAISE EXCEPTION 'expected % team-owned identity triggers; found %',
      cardinality(v_team_tables), v_trigger_count;
  END IF;
  FOREACH v_table IN ARRAY v_team_tables LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_trigger AS t
      WHERE t.tgrelid = format('public.%I', v_table)::regclass
        AND t.tgfoid = v_helper_oid
        AND t.tgname = 'phase2_team_identity_guard'
        AND NOT t.tgisinternal AND t.tgenabled <> 'D'
    ) THEN
      RAISE EXCEPTION 'public.% is missing its Stage 3 identity guard trigger', v_table;
    END IF;
  END LOOP;

  FOREACH v_helper IN ARRAY ARRAY[
    'phase2_can_read_team_member(uuid,uuid)',
    'phase2_team_roster(uuid)',
    'phase2_can_read_presence(uuid)'
  ] LOOP
    v_helper_oid := to_regprocedure('public.' || v_helper);
    IF v_helper_oid IS NULL OR NOT EXISTS (
         SELECT 1 FROM pg_proc AS p
         WHERE p.oid = v_helper_oid
           AND p.prosecdef
           AND p.proconfig @> ARRAY['search_path=public, pg_temp']::TEXT[]
       ) OR has_function_privilege('anon', v_helper_oid, 'EXECUTE')
         OR NOT has_function_privilege('authenticated', v_helper_oid, 'EXECUTE')
         OR has_function_privilege('service_role', v_helper_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'public.% is missing or has an unsafe Stage 3 helper grant', v_helper;
    END IF;
  END LOOP;

  v_helper_oid := to_regprocedure('public.phase2_guard_team_member_write()');
  IF v_helper_oid IS NULL OR NOT EXISTS (
       SELECT 1 FROM pg_proc AS p
       WHERE p.oid = v_helper_oid
         AND p.prosecdef
         AND p.proconfig @> ARRAY['search_path=public, pg_temp']::TEXT[]
     ) OR has_function_privilege('anon', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('authenticated', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('service_role', v_helper_oid, 'EXECUTE')
     OR NOT EXISTS (
       SELECT 1 FROM pg_trigger AS t
       WHERE t.tgrelid = 'public.team_members'::regclass
         AND t.tgfoid = v_helper_oid
         AND t.tgname = 'phase2_team_member_write_guard'
         AND NOT t.tgisinternal AND t.tgenabled <> 'D'
     ) THEN
    RAISE EXCEPTION 'team membership insert/update guard is missing or has unsafe grants';
  END IF;

  -- Full profile rows stay self-private and browser updates are column-scoped.
  IF has_column_privilege('authenticated', 'public.profiles', 'user_id', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'account_id', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'carrybee_role', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'account_role', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'is_active', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'force_password_change', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'email', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'epid', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'designation', 'UPDATE')
     OR NOT has_column_privilege('authenticated', 'public.profiles', 'full_name', 'UPDATE')
     OR NOT has_column_privilege('authenticated', 'public.profiles', 'preferred_locale', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.accounts', 'owner_user_id', 'UPDATE')
     OR NOT has_column_privilege('authenticated', 'public.accounts', 'name', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.contact_notes', 'user_id', 'UPDATE')
     OR NOT has_column_privilege('authenticated', 'public.contact_notes', 'note_text', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.api_keys', 'INSERT')
     OR has_table_privilege('authenticated', 'public.api_keys', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.api_keys', 'DELETE')
     OR has_column_privilege('authenticated', 'public.api_keys', 'revoked_at', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.contact_notes', 'account_id', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.contact_notes', 'contact_id', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.contact_notes', 'created_at', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.notifications', 'title', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.notifications', 'body', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.notifications', 'user_id', 'UPDATE')
     OR NOT has_column_privilege('authenticated', 'public.notifications', 'read_at', 'UPDATE') THEN
    RAISE EXCEPTION 'Stage 3 profile, account, note, or API-key column grants are too broad';
  END IF;

  -- Alternate paths that previously bypassed account RLS are closed or now
  -- invoke the current team helpers before doing a write.
  IF NOT EXISTS (
       SELECT 1 FROM pg_proc AS p
       WHERE p.oid = 'public.dashboard_overview(integer,text)'::regprocedure
         AND NOT p.prosecdef
     ) OR has_function_privilege('anon', 'public.dashboard_overview(integer,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.dashboard_overview(integer,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'dashboard_overview is not an authenticated SECURITY INVOKER RPC';
  END IF;
  IF has_function_privilege('anon', 'public.is_account_member(uuid,public.account_role_enum)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.is_account_member(uuid,public.account_role_enum)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.is_account_member(uuid,public.account_role_enum)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.set_member_role(uuid,public.account_role_enum)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.set_member_role(uuid,public.account_role_enum)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.set_member_role(uuid,public.account_role_enum)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.remove_account_member(uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.remove_account_member(uuid)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.remove_account_member(uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.transfer_account_ownership(uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.transfer_account_ownership(uuid)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.transfer_account_ownership(uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.redeem_invitation(text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.redeem_invitation(text)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.redeem_invitation(text)', 'EXECUTE')
     OR NOT has_function_privilege('anon', 'public.peek_invitation(text)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.peek_invitation(text)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.peek_invitation(text)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.create_broadcast_with_recipients(uuid,uuid,text,text,text,integer,uuid[],jsonb)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.create_broadcast_with_recipients(uuid,uuid,text,text,text,integer,uuid[],jsonb)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.create_broadcast_with_recipients(uuid,uuid,text,text,text,integer,uuid[],jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.merge_duplicate_contacts()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.merge_duplicate_contacts()', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.merge_duplicate_contacts()', 'EXECUTE')
     OR has_function_privilege('anon', 'public.merge_duplicate_conversations()', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.merge_duplicate_conversations()', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.merge_duplicate_conversations()', 'EXECUTE') THEN
    RAISE EXCEPTION 'a retired legacy account or unscoped service RPC remains executable';
  END IF;
  IF has_function_privilege('anon', 'public.match_ai_knowledge_fts(uuid,text,integer)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.match_ai_knowledge_semantic(uuid,text,integer)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.match_ai_knowledge_fts(uuid,text,integer)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.match_ai_knowledge_semantic(uuid,text,integer)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.match_ai_knowledge_fts(uuid,text,integer)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.match_ai_knowledge_semantic(uuid,text,integer)', 'EXECUTE') THEN
    RAISE EXCEPTION 'AI knowledge search RPCs are not service-role-only; application authorization remains Stage 4';
  END IF;
  -- The browser flow editor and broadcast sender use the user-scoped client for
  -- these team-checked RPCs; keep their service-role execution disabled until
  -- Stage 4 explicitly authorizes any server-side callers.
  IF has_function_privilege('anon', 'public.replace_flow_nodes(uuid,jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.replace_flow_nodes(uuid,jsonb)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.replace_flow_nodes(uuid,jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.replace_flow_graph(uuid,jsonb,jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.replace_flow_graph(uuid,jsonb,jsonb)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.replace_flow_graph(uuid,jsonb,jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.acquire_broadcast_delivery_lease(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.acquire_broadcast_delivery_lease(uuid)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.acquire_broadcast_delivery_lease(uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.renew_broadcast_delivery_lease(uuid,timestamptz)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.renew_broadcast_delivery_lease(uuid,timestamptz)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.renew_broadcast_delivery_lease(uuid,timestamptz)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.broadcast_delivery_in_flight(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.broadcast_delivery_in_flight(uuid)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.broadcast_delivery_in_flight(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'flow/broadcast RPC grants do not match their team authorization boundaries';
  END IF;

  -- SECURITY DEFINER search, webhook, webhook-counter, queue, and automation
  -- functions are internal service paths only; none is a browser RPC. Trigger
  -- functions are not client-callable, including through their default PUBLIC
  -- EXECUTE ACL. The two team-aware flow RPCs above are authenticated-only.
  FOREACH v_helper IN ARRAY ARRAY[
    'public._bcast_bump(uuid,text,integer)',
    'public.recompute_broadcast_counts(uuid)',
    'public.record_webhook_failure(uuid,integer)',
    'public.bump_conversation_on_inbound(uuid,text)',
    'public.claim_ai_reply_slot(uuid,integer)',
    'public.list_timed_out_flow_runs(timestamptz,integer)',
    'public.increment_automation_execution_count(uuid)',
    'public.increment_flow_execution_count(uuid)'
  ] LOOP
    v_helper_oid := to_regprocedure(v_helper);
    IF v_helper_oid IS NULL
       OR has_function_privilege('anon', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('authenticated', v_helper_oid, 'EXECUTE')
       OR NOT has_function_privilege('service_role', v_helper_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'internal service RPC % is missing or exposed to browser roles', v_helper;
    END IF;
  END LOOP;

  FOREACH v_helper IN ARRAY ARRAY[
    'public.handle_new_user()',
    'public.carrybee_google_identity_guard()',
    'public.notify_conversation_assigned()',
    'public.enforce_conversation_assignee_membership()',
    'public.enforce_carrybee_auth_email()',
    'public.clear_carrybee_first_password_change()',
    'public.guard_carrybee_legacy_account_move()',
    'public.enforce_account_identity_columns()',
    'public.enforce_profile_privilege_columns()',
    'public.sync_carrybee_account_role()',
    'public.broadcast_recipient_aggregate_trigger()',
    'public.track_conversation_message_times()',
    'public.update_updated_at_column()',
    'public.stamp_conversation_closed_at()',
    'public.stamp_deal_closed_at()',
    'public._bcast_cols_for_status(text)',
    'public.phase2_enforce_relationship_consistency()'
  ] LOOP
    v_helper_oid := to_regprocedure(v_helper);
    IF v_helper_oid IS NULL
       OR has_function_privilege('anon', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('authenticated', v_helper_oid, 'EXECUTE')
       OR has_function_privilege('service_role', v_helper_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'internal trigger function % is missing or has a direct EXECUTE grant', v_helper;
    END IF;
  END LOOP;

  IF has_function_privilege('authenticated', 'public.carrybee_is_super_admin(uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.carrybee_is_team_lead(uuid,uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.carrybee_can_be_team_member(uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.carrybee_is_team_member(uuid,uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'legacy arbitrary-user CarryBee role probes remain browser-callable';
  END IF;

  -- The old public-media URL paths are private and no legacy bucket policy may
  -- still authorize browser reads/writes. Avatars remain a separate public asset.
  IF EXISTS (
       SELECT 1 FROM storage.buckets
       WHERE id IN ('flow-media', 'chat-media') AND public
     ) OR (
       SELECT count(*) FROM pg_policies
       WHERE schemaname = 'storage' AND tablename = 'objects'
         AND policyname IN ('phase2_flow_media_browser_deny', 'phase2_chat_media_browser_deny')
         AND cmd = 'ALL'
         AND roles && ARRAY['anon', 'authenticated']::name[]
         AND COALESCE(qual, '') ILIKE '%false%'
         AND COALESCE(with_check, '') ILIKE '%false%'
     ) <> 2 OR EXISTS (
       SELECT 1 FROM pg_policies
       WHERE schemaname = 'storage' AND tablename = 'objects'
         AND policyname NOT IN ('phase2_flow_media_browser_deny', 'phase2_chat_media_browser_deny')
         AND (COALESCE(qual, '') || ' ' || COALESCE(with_check, ''))
             ILIKE ANY (ARRAY['%flow-media%', '%chat-media%'])
     ) THEN
    RAISE EXCEPTION 'flow/chat media storage is not fail-closed under team migration 066';
  END IF;

  -- Google sign-in + roster sync (migration 067): the two new tables
  -- exist, are RLS-protected and browser-denied, and both halves of the
  -- roster guard are in place (signup trigger + Google identity guard).
  IF to_regclass('public.carrybee_provision_teams') IS NULL
     OR to_regclass('public.carrybee_audit_log') IS NULL THEN
    RAISE EXCEPTION 'migration 067 roster/audit tables are missing';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM pg_class
    WHERE oid IN (
        'public.carrybee_provision_teams'::regclass,
        'public.carrybee_audit_log'::regclass
      )
      AND NOT relrowsecurity
  ) THEN
    RAISE EXCEPTION 'migration 067 roster/audit tables are missing row level security';
  END IF;
  IF (SELECT count(*) FROM pg_policies
       WHERE schemaname = 'public'
         AND tablename IN ('carrybee_provision_teams', 'carrybee_audit_log')
         AND policyname = 'phase2_browser_deny'
         AND cmd = 'ALL'
         AND roles && ARRAY['anon', 'authenticated']::name[]
         AND COALESCE(qual, '') ILIKE '%false%'
         AND COALESCE(with_check, '') ILIKE '%false%') <> 2 THEN
    RAISE EXCEPTION 'migration 067 roster/audit tables are not browser-denied';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc
    WHERE proname = 'handle_new_user'
      AND prosrc ILIKE '%carrybee_provision_teams%'
      AND prosrc ILIKE '%v_is_google%'
  ) THEN
    RAISE EXCEPTION 'handle_new_user does not carry the Google/roster guard';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname = 'carrybee_google_identity_guard'
      AND tgrelid = 'auth.identities'::regclass
      AND NOT tgisinternal
  ) THEN
    RAISE EXCEPTION 'carrybee_google_identity_guard trigger is missing';
  END IF;

  RAISE NOTICE 'schema verification passed';
END
$$;

-- Two things this file has already been burned by, both verified in CI
-- rather than assumed:
--
-- 1. It must contain EXACTLY ONE statement. `supabase db query --file`
--    sends the whole file as a prepared statement, and a second
--    top-level statement fails with the distinctly unhelpful "cannot
--    insert multiple commands into a prepared statement" (commit
--    f91a6c8). Add assertions INSIDE the DO block above; do not append
--    a second one.
--
-- 2. A RAISE in here really does fail the job. A deliberately false
--    assertion (commit 42c7db0, run 31579334056) surfaced as
--    `failed to execute query: error: ...` and exited 1. This is not a
--    decorative green tick.
