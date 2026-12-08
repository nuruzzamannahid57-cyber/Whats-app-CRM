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
      AND (qual LIKE '%avatars%' OR qual LIKE '%flow-media%' OR qual LIKE '%chat-media%')
  ) THEN
    RAISE EXCEPTION
      'a storage SELECT policy on avatars/flow-media/chat-media still applies to anon — migration 043 did not apply';
  END IF;
  IF (
    SELECT COUNT(*) FROM pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects' AND cmd = 'SELECT'
      AND roles = ARRAY['authenticated']::name[]
      AND policyname IN (
        'Users can read their own avatar',
        'Members can read flow media',
        'Members can read chat media'
      )
  ) <> 3 THEN
    RAISE EXCEPTION
      'the scoped storage SELECT policies are missing — migration 043 did not apply';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(ARRAY[
      'public._bcast_bump(uuid,text,integer)',
      'public.recompute_broadcast_counts(uuid)',
      'public.claim_ai_reply_slot(uuid,integer)',
      'public.record_webhook_failure(uuid,integer)',
      'public.merge_duplicate_contacts()',
      'public.merge_duplicate_conversations()'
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
       OR NOT has_function_privilege('authenticated', v_helper_oid, 'EXECUTE') THEN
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
     OR has_function_privilege('authenticated', v_helper_oid, 'EXECUTE') THEN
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
