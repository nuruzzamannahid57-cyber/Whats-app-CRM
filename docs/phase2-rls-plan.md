# Phase 2: Team-scoped RLS plan

> **Partial rollout only.** Migration `066_phase2_team_rls.sql` and the Stage 3 database schema/behavior coverage are implemented, but Phase 2 is not complete. Stage 4 application/service-role authorization, route/RPC tests, security review, and owner sign-off remain. Do not use production merchant/customer data; keep using synthetic/test data only.
>
> **Legacy account boundary:** this plan does not authorize merging accounts or moving rows between accounts. Migration `062_guard_legacy_account_moves.sql` must remain enabled and unchanged; no account-move bypass is part of Phase 2.

## Status and rollout rule

This plan is the specification and audit checklist. Stage 3 database policies and schema/behavior coverage are implemented in migration `066_phase2_team_rls.sql`; that work does not authorize service-role application paths, which remain a separate Stage 4 requirement. Implementation is staged: (1) inventory, (2) schema/backfill, (3) RLS and alternate-path review, (4) application/service code, (5) behavior and route/RPC tests, and (6) docs/gates. Completing Stage 3 does not authorize production use. The production merchant-data warning remains until the owner signs off after security review; contributors must not remove it.

## 1. Fixed authorization decisions

These decisions are intentional and must not drift during implementation:

- Access is the union of the caller's active `team_members` rows. `profiles.account_role` and `profiles.account_id` are compatibility/audit fields only and grant no team access.
- The global `profiles.carrybee_role` is consulted only for an active `super_admin`. A super-admin's global access is explicit in helper functions and policies; global `team_lead`, `member`, and `viewer` values grant no access to an unassigned team.
- `role_in_team` decides permissions inside each team: `team_lead` can do full CRM work and manage ordinary `member`/`viewer` memberships only in their teams, but cannot grant `team_lead` or `super_admin`; `member` can do ordinary CRM work but cannot manage memberships; `viewer` is read-only and cannot insert, update, delete, send, or trigger other mutations. `super_admin` can read/manage team-owned CRM data and memberships across teams, with privileged global actions explicitly guarded and audited.
- Every helper and every table/storage policy denies access if there is no profile, `is_active = false`, **or** `force_password_change = true`, regardless of role or stale JWT claims. A membership removal takes effect on the next statement; no role/team list is trusted from a JWT claim.
- New team-owned rows carry an explicit `team_id`. A selected team must be among the caller's active memberships unless the caller is an active super-admin. Parent and child rows must share one team; forged team, account, contact, conversation, broadcast, flow, automation, or other parent IDs are rejected by constraints/triggers and policy `WITH CHECK`, not silently repaired.
- Existing rows are assigned to an explicitly documented default team **per existing account**. The migration may add memberships to `team_members` for profiles belonging to that same account, but it does not update any profile's `account_id`, merge accounts, or move rows between accounts. Account membership is only a one-time backfill input; after cutover, policies consult `team_members` only. Default-team memberships are seeded as ordinary `member` roles (not inferred from global team-lead/member roles); super-admin remains the only global role.
- `team_members` is the only ongoing team-access source. A roster change does not authorize access merely because two profiles share an account.

### Deliberate treatment of account-wide and user-private surfaces

These objects are deliberately outside team CRM RLS; they are not allowed to inherit access from a row's legacy `account_id` by accident:

| Surface | Phase 2 decision |
| --- | --- |
| `profiles` | User-private for full profile/security fields. The user can read/update only allowed fields on their own row. A separate safe team-roster projection may expose only display name/avatar and the per-team role to users who share that active team; it must not expose email, account IDs, global roles, inactive/password-gated identities, or unrelated profile fields. |
| `accounts` | Legacy per-profile/account compatibility data only. No account role grants CRM or team access. Keep account rows isolated and preserve their IDs; ordinary client access is self/explicit-admin only. |
| `account_invitations` | Legacy account invitation surface; it must not create team access or move CarryBee profiles. Disable/retire the legacy redeem path for ordinary CarryBee users. Do not change or bypass the `062` profile account-move guard. |
| `api_keys` | User-private credentials owned by `created_by` (not account-wide). Every `/api/v1` request must resolve the key owner, re-check `is_active` and `force_password_change`, and require an explicit team context that is currently in that owner's `team_members` union. A key never expands its owner's team membership. Keep hashing, revocation, expiry and scope checks. |
| `ai_configs`, `ai_knowledge_documents`, `ai_knowledge_chunks`, `ai_usage_log` | Account-wide administrative/secret configuration, not team grants. Direct reads and writes are super-admin-only; trusted AI/service paths may use them only after independently verifying the acting user/team and the referenced conversation/contact's team. Search RPCs must constrain by the authorized team context and must not return another team's content. Preserve encryption of provider keys. Usage is administrative billing data. |
| `notifications` | User-private. A user sees/marks only their own notifications, and a notification referring to CRM data is readable only while they remain a member of that data's team. The assignment trigger must verify the assigned user belongs to the conversation's team. |
| `member_presence` | A user's own heartbeat is private; presence is visible only to people sharing an active team with that user. Presence writes derive user identity from `auth.uid()` and never trust a client account/team ID. |
| `whatsapp_config` and `message_templates` | Account-wide integration configuration for the business WABA, managed only through guarded super-admin/configuration paths. They are not team access grants. Service sending is permitted only after the caller/run has been checked against the explicit team and parent record. Keep access-token encryption and webhook signature checks. |
| `carrybee_user_provisions` | IT provisioning allow-list, service-role only, no browser access. |
| `pending_message_statuses`, `automation_pending_executions` | Internal service queues, service-role only. No authenticated/anon read or write policy; queue processing must re-check the owning message/conversation or automation team in application code. |
| `teams`, `team_members` | Team-scoped authorization metadata. The user's `team_members` rows control access; only super-admin can manage all teams, while a team lead can manage ordinary memberships only in their own team. |

### Per-account default-team backfill design

Add a nullable, unique legacy-account mapping to `teams` (for migration/bookkeeping only) and create exactly one deterministic `Legacy account <short account UUID>` team for each existing `accounts.id`. Backfill every team-owned row with the team mapped from that row's existing `account_id`, and create ordinary `member` rows in `team_members` for profiles whose unchanged `profiles.account_id` equals that account. Do not use `account_role` to grant membership or promote a role. This preserves existing account isolation without merging or moving account-owned rows. New roster/business teams remain separate teams; changing team membership later is an explicit roster operation. The migration must abort on an orphan account ID, missing account, duplicate mapping, or inconsistent parent/account relationship rather than guessing.

## 2. Stage 1 inventory: database and application surfaces

The inventory below describes the current schema and the intended Phase 2 owner/policy model. Existing account-based policies, current grants, and current RLS enablement are not evidence that team isolation is implemented. App-managed objects in Supabase's `auth` and `storage` schemas are identified separately. Supabase system catalogs and extension-owned objects are not application data surfaces.

### 2.1 Public tables (all 40 current application tables)

| Table | Current owning relationship / current policy family | Phase 2 owner and chosen policy model |
| --- | --- | --- |
| `account_invitations` | `account_id`; account-admin policies; token RPCs | Legacy invitation only; no team grant. Disable ordinary CarryBee redemption; preserve `062` guard. Super-admin/admin-only service path if retained. |
| `accounts` | `profiles.account_id` and legacy `owner_user_id`; account-member policies | Compatibility only, never authorize team data. Keep each account isolated; self/explicitly guarded super-admin access. |
| `ai_configs` | `account_id`, `created_by`; account-member policies; encrypted BYO provider key | Account-wide secret config; super-admin-only direct access; team-checked server use only. |
| `ai_knowledge_chunks` | `document_id` and legacy `account_id`; account-member policies | Child of `ai_knowledge_documents`; must match its document's administrative scope. Search and retrieval must additionally validate the current conversation's team. |
| `ai_knowledge_documents` | `account_id`, `created_by`; account-member policies | Account-wide administrative knowledge; super-admin-only direct management; team-filtered server retrieval. |
| `ai_usage_log` | `account_id`, optional `conversation_id`; admin read policy; service inserts | Administrative billing log. Service writes derive team from the conversation; super-admin-only direct reads; no user-controlled inserts. |
| `api_keys` | `account_id`, `created_by`; account-member read/admin-write policies | User-private key owner (`created_by`); public API requests are restricted to a team the owner currently belongs to. Keep key hash, expiry, revoke, and scope protections. |
| `automation_logs` | `automation_id`, `contact_id`, `user_id`, legacy `account_id`; account read policy | Child of automation; contact (if present) must be in the same team. Team-readable according to role; service writes must check automation/contact ownership. |
| `automation_pending_executions` | `automation_id`, `contact_id`, `log_id`, `parent_step_id`, `user_id`, `account_id`; RLS with no policies | Service-only queue; bind to the automation's team and require referenced contact/log/step to match. Explicit deny policy for browser roles. |
| `automation_steps` | `automation_id`, `parent_step_id`; parent-join account policy | Child of `automations`; parent/step references must be in one team. Team-readable/writable under CRM role matrix. |
| `automations` | `user_id`, `account_id`; account policies | Direct `team_id`; team-readable/manageable by lead/member, read-only by viewer. Engine paths must validate the trigger's team. |
| `broadcast_recipients` | `broadcast_id`, `contact_id`; parent-join account policies | Child of `broadcasts`; referenced contact must share the broadcast's team. Team-scoped read/work; sending is a member/lead mutation only. |
| `broadcasts` | `user_id`, `account_id`; account policies | Direct `team_id`; role matrix applies. Leases and send RPCs must check team ownership. |
| `carrybee_user_provisions` | Email allow-list, service role only; RLS with no policies | IT-only provisioning; service-role only and explicitly deny anon/authenticated. |
| `contact_custom_values` | `contact_id`, `field_id`; contact parent-join account policy | Child of contact and custom field; both parents must be in the same team. Team role matrix applies. |
| `contact_notes` | `contact_id`, `user_id`, legacy `account_id`; account policies | Child of contact; note author is audit only. Team role matrix applies. |
| `contact_tags` | `contact_id`, `tag_id`; contact parent-join account policy | Both contact and tag must be in the same team. Team role matrix applies. |
| `contacts` | `user_id`, `account_id`; account policies | Direct non-null `team_id`; all contact reads/writes and imports scoped to selected team. |
| `conversations` | `contact_id`, `assigned_agent_id`, `user_id`, `account_id`; account policies and assignee trigger | Direct non-null `team_id`; contact and assigned agent must belong to that team. Team role matrix applies. |
| `custom_fields` | `user_id`, `account_id`; account/admin policies | Direct non-null `team_id`; contact values must reference a field in the same team. |
| `deals` | `contact_id`, `pipeline_stage_id`, `user_id`, `account_id`; account policies | Direct non-null `team_id`; contact, stage and pipeline must agree on team. |
| `flow_nodes` | `flow_id`; parent-join account policies | Child of `flows`; `replace_flow_graph`/node RPCs validate the parent team and every node. |
| `flow_run_events` | `flow_run_id`; parent-join account SELECT; service writes | Child of `flow_runs`; service-only writes with run/flow/team consistency; team-readable according to viewer/CRM role. |
| `flow_runs` | `flow_id`, `contact_id`, `conversation_id`, `user_id`, `account_id`; account SELECT; service writes | Child of flow and runtime conversation/contact; all referenced IDs must resolve to one team. Service queue/timeout operations validate ownership. |
| `flows` | `user_id`, `account_id`; account policies | Direct non-null `team_id`; team role matrix applies. |
| `member_presence` | `user_id`, `account_id`; account SELECT; `touch_presence` definer writes | User-owned heartbeat; visible only to shared active team members, and the RPC updates only `auth.uid()`'s row. |
| `message_reactions` | `message_id`; message→conversation parent-join policies | Child of message→conversation; team is derived/checked through the message parent. Reactions are CRM mutations and denied to viewers. |
| `message_templates` | `account_id`, `user_id`; account/settings policies | Account-wide WABA configuration; super-admin-managed. A template never grants access to a team's conversations or contacts. |
| `messages` | `conversation_id`, `user_id`, `account_id`; conversation parent-join policies; service inserts | Child of conversation; conversation/team and account compatibility value must match. Team-readable; sends/inserts require member/lead and a checked server path. |
| `notifications` | `user_id`, `conversation_id`, `contact_id`, `account_id`; own-row policies | User-private with current team-membership validation for CRM references; assignment trigger verifies same-team recipient. |
| `pending_message_statuses` | `account_id`, `wamid`; RLS and browser grants revoked | Internal status queue; derive owning team through the message/conversation mapping, service-only and explicitly deny browser roles. |
| `pipeline_stages` | `pipeline_id`; parent-join account policies | Child of `pipelines`; stage and deals must agree on team. |
| `pipelines` | `user_id`, `account_id`; account policies | Direct non-null `team_id`; team role matrix applies. |
| `profiles` | `user_id`, `account_id`; self/team-account select; protected profile trigger | Full profile is user-private. Add a separate minimal same-team roster projection; never use `account_role` for team access. |
| `quick_replies` | `account_id`, `user_id`; account policies | Direct non-null `team_id`; team-local CRM work; viewers are read-only. |
| `tags` | `user_id`, `account_id`; account policies | Direct non-null `team_id`; contact-tag join must stay within that team. |
| `team_members` | `(team_id,user_id)`, `role_in_team`; CarryBee team/lead policies | Sole team-access source. Active users only; team leads may manage ordinary members/viewers only within their teams; super-admin is explicit. |
| `teams` | Global team metadata; current member/lead policies | Team metadata; a user sees only their teams, except an active super-admin. Legacy-account mapping is migration bookkeeping, not an authorization grant. |
| `webhook_endpoints` | `account_id`, `created_by`; account/admin policies | Direct `team_id`; endpoint events are team-local. Delivery and public API management must prove ownership before service-role reads/writes. |
| `whatsapp_config` | `account_id`, `user_id`; encrypted token; account/settings policies | Account-wide WABA config, super-admin-managed. The webhook's account/config lookup is not permission to read/write CRM data outside a separately checked team. |

### 2.2 Views and materialized views

| Object | Current owner / access | Phase 2 model |
| --- | --- | --- |
| Public schema views | No public view or materialized view is created by the migrations currently in this repository. | Keep the inventory assertion updated if one is added. Any team-data view must be security-invoker where possible, or have a reviewed fixed-search-path definer that calls the same active/team helpers and is covered by behavior tests. |
| `dashboard_overview` | Not a view: a `SECURITY DEFINER` RPC returning aggregate JSON. | Treat as an alternate data path; filter every aggregate by `user_team_ids()` and gate inactive/password-change users before returning anything. |
| Supabase `storage.objects` | Supabase-managed table, protected by Storage RLS policies below. | Bucket/object key ownership must follow the same team policy; server-side Storage access must independently validate team ownership. |

### 2.3 RPC inventory (PostgREST-callable functions)

| RPC/function | Current behavior / privilege | Phase 2 owning-team relationship and policy decision |
| --- | --- | --- |
| `is_account_member(uuid,account_role_enum)` | Stable `SECURITY DEFINER`; legacy account policies | Remove from all CRM authorization. It may remain only for explicitly account-private compatibility surfaces; it cannot infer a team or override a team policy. |
| `carrybee_is_super_admin(uuid)`, `carrybee_is_team_lead(uuid,uuid)`, `carrybee_is_team_member(uuid,uuid)`, `carrybee_can_be_team_member(uuid)` | Stable `SECURITY DEFINER`; authenticated/service grants | Replace/retire where needed. All return false for inactive/password-gated users. Do not expose arbitrary-user membership probes unnecessarily; team role checks must be team-local. |
| `carrybee_sync_memberships(jsonb,boolean)` | `SECURITY DEFINER`, service-role only; trusted roster seeding | Membership writes only; validate the target team/user and permitted role server-side. Never moves profiles/accounts or CRM rows. |
| `dashboard_overview(integer,text)` | Stable `SECURITY DEFINER`, authenticated; aggregate dashboard data | Filter every aggregate by team; role/read-only and inactive/password gates apply. Add RPC tests for cross-team and no-membership users. |
| `filter_contacts_by_tags(uuid[],text,integer,integer)` | Stable invoker RPC, authenticated | Contact/tag inputs and result rows must all be in an explicitly authorized team; forged tag IDs cannot widen results. |
| `touch_presence(text)` | `SECURITY DEFINER`, authenticated; writes own presence | Derive user from `auth.uid()`, require active/non-gated profile, and do not accept account/team IDs from caller. |
| `peek_invitation(text)` | Stable `SECURITY DEFINER`, anon/authenticated; token-hash lookup | Legacy invitation preview only. Do not disclose team/CRM data; keep bounded token behavior and retire if the legacy invitation route is disabled. |
| `redeem_invitation(text)` | `SECURITY DEFINER`, authenticated; legacy profile/account move | Must not grant team access or move a CarryBee profile. Keep `062` guard unchanged and test rejected moves. |
| `set_member_role(uuid,account_role_enum)`, `remove_account_member(uuid)`, `transfer_account_ownership(uuid)` | `SECURITY DEFINER`, authenticated; legacy account membership RPCs | Retire/disable for team membership or replace with team-local role operations. They may not promote a global role or grant access outside `team_members`; preserve the `062` guard. |
| `create_broadcast_with_recipients(uuid,uuid,text,text,text,integer,uuid[],jsonb)` | `SECURITY DEFINER`, service-role only; creates broadcast and recipients (obsolete overloads must remain absent) | Validate one explicit team for broadcast, contacts, creator and recipients before any write; super-admin/member rules apply at the authenticated caller boundary. |
| `acquire_broadcast_delivery_lease(uuid)`, `renew_broadcast_delivery_lease(uuid,timestamptz)`, `broadcast_delivery_in_flight(uuid)` | Lease acquisition/renewal definer RPCs plus stable invoker read; authenticated/service grants | Each broadcast ID must be team-readable/workable by the caller; service callers must pass an application-level team/owner check. |
| `bump_conversation_on_inbound(uuid,text)` | `SECURITY DEFINER`, service-role internal message-time update | Resolve conversation and team from the parent; service path must verify the webhook's selected WABA/team before calling. |
| `claim_ai_reply_slot(uuid,integer)` | `SECURITY DEFINER`, service-role only; increments conversation AI counter | Resolve conversation team and require a service-side team ownership check before claiming. |
| `match_ai_knowledge_fts(uuid,text,integer)`, `match_ai_knowledge_semantic(uuid,vector,integer)` | Invoker search RPCs, authenticated/service | Account IDs cannot scope authorization. Bind search to an explicit authorized team/conversation and ensure documents/chunks cannot cross that scope. |
| `replace_flow_nodes(uuid,jsonb)`, `replace_flow_graph(uuid,jsonb,jsonb)` | `SECURITY DEFINER`, authenticated/service; replaces graph | Verify caller's team role on the flow and validate every flow/node reference stays in that team, including JSON edge targets. |
| `list_timed_out_flow_runs(timestamptz,integer)` | Stable `SECURITY DEFINER`, service-role only | Queue results must be joined to flow/team ownership; the cron must re-check team before processing each run. |
| `increment_automation_execution_count(uuid)`, `increment_flow_execution_count(uuid)` | `SECURITY DEFINER`, service-role only counters | IDs must resolve to the explicitly selected automation/flow team; no unbounded ID updates. |
| `record_webhook_failure(uuid,integer)` | `SECURITY DEFINER`; currently needs explicit grant review | Restrict execute to service role and verify the endpoint/team. The current unrestricted/default execute surface must not survive Phase 3. |
| `recompute_broadcast_counts(uuid)`, `merge_duplicate_contacts()`, `merge_duplicate_conversations()` | `SECURITY DEFINER`, internal maintenance; merge routines are account-scoped today | Restrict to trusted service/admin execution; each query/merge must be partitioned by team and must never cross account or team. Do not execute a data merge as part of this phase. |
| `peek_invitation(text)`, `redeem_invitation(text)` | Listed above; SECURITY DEFINER invitation paths | This duplicate mention records that both are alternate paths; see the policy above. |

### 2.4 SECURITY DEFINER and trigger-function inventory

Every current `SECURITY DEFINER` function is listed here, including functions not intended as a PostgREST RPC. `search_path` and execute grants must be reviewed in the final migration; no client-executable function may bypass the table policy contract.

| Function | Current use | Phase 2 decision |
| --- | --- | --- |
| `_bcast_bump(uuid,text,integer)` | Internal dynamic aggregate counter update | Internal only; retain strict column allow-list and service/trigger-only execute. Its broadcast ID is team-owned. |
| `broadcast_recipient_aggregate_trigger()` | Trigger on `broadcast_recipients` | Parent/team integrity required; never let a forged recipient update aggregate another team's broadcast. |
| `recompute_broadcast_counts(uuid)` | Broadcast maintenance RPC/trigger helper | Restrict execute; aggregate only recipients of that broadcast after checking parent team. |
| `record_webhook_failure(uuid,integer)` | `SECURITY DEFINER` endpoint-failure counter; grant surface needs review | Service-only execute and endpoint/team ownership validation; the current default execute surface must not survive Phase 3. |
| `bump_conversation_on_inbound(uuid,text)` | Webhook conversation update | Team-check conversation before invoking. |
| `carrybee_can_be_team_member(uuid)` | Team-membership helper | Inactive/password-gate required; restrict arbitrary-user checks. |
| `carrybee_is_super_admin(uuid)` | Global role helper | Must only treat an active, non-gated profile as super-admin; caller-facing helper should not permit user-id spoofing. |
| `carrybee_is_team_lead(uuid,uuid)` | Team role helper | Membership and active/password checks; no cross-team use. |
| `carrybee_is_team_member(uuid,uuid)` | Team access helper | Membership and active/password checks; no arbitrary-user lookup leak. |
| `carrybee_sync_memberships(jsonb,boolean)` | Trusted seed membership sync | Service-role only; validate payload roles/teams/users; no account or data movement. |
| `claim_ai_reply_slot(uuid,integer)` | AI counter claim | Service-role only; verify conversation team in caller before call. |
| `acquire_broadcast_delivery_lease(uuid)` | Broadcast lease | Team check in the function itself; do not rely on service-role caller alone. |
| `renew_broadcast_delivery_lease(uuid,timestamptz)` | Broadcast lease renewal | Team check in the function itself. |
| `create_broadcast_with_recipients(...,jsonb)` | Atomic broadcast create | Team/recipient/contact/actor validation required; service-only grant. |
| `dashboard_overview(integer,text)` | Dashboard aggregate | Replace account aggregates with team-aware queries and inactive/password gate. |
| `enforce_carrybee_auth_email()` | Auth email-change trigger | Keep fixed search path and provisioning checks. |
| `enforce_conversation_assignee_membership()` | Conversation assignee trigger | Validate assignee membership in `NEW.team_id`; account equality is not enough. |
| `handle_new_user()` | Auth signup trigger | Keep provisioning/domain restrictions and force-password gate; never create team access implicitly from a global role. |
| `increment_automation_execution_count(uuid)` | Automation counter | Bound by automation's owning team. |
| `increment_flow_execution_count(uuid)` | Flow counter | Bound by flow's owning team. |
| `is_account_member(uuid,account_role_enum)` | Legacy account RLS helper | Do not use for team-owned data; preserve only for explicitly private compatibility surfaces. |
| `list_timed_out_flow_runs(timestamptz,integer)` | Service cron query | Service-only and return only rows whose flow/team parent is valid. |
| `merge_duplicate_contacts()` | Internal duplicate-contact merge | Do not run as part of Phase 2; if retained, constrain all candidate/child updates to one team and same account. |
| `merge_duplicate_conversations()` | Internal duplicate-conversation merge | Do not run as part of Phase 2; if retained, constrain all candidate/child updates to one team and same account. |
| `notify_conversation_assigned()` | Assignment notification trigger | Notify only a currently active member of the same team; validate contact/team consistency. |
| `peek_invitation(text)` | Legacy token lookup | No CRM data; avoid leaking account details after invitation flow retirement. |
| `redeem_invitation(text)` | Legacy invitation redemption | No bypass to migration 062; must not grant teams or move profile/account rows. |
| `remove_account_member(uuid)` | Legacy account member RPC | Retire/disable from CarryBee team management; does not represent a team membership delete. |
| `renew_broadcast_delivery_lease(uuid,timestamptz)` | Broadcast lease renewal | Team check required. |
| `replace_flow_graph(uuid,jsonb,jsonb)` | Flow graph transaction | Flow owner/team check and child consistency required. |
| `replace_flow_nodes(uuid,jsonb)` | Flow node transaction | Flow owner/team check and child consistency required. |
| `set_member_role(uuid,account_role_enum)` | Legacy account role RPC | Retire/disable; global `carrybee_role` and team role changes use separate guarded paths. |
| `touch_presence(text)` | Own-presence heartbeat | User identity from `auth.uid()`; active/password gate required. |
| `track_conversation_message_times()` | Message trigger | It may update only the message's conversation parent; that parent is the source of team scope. |
| `transfer_account_ownership(uuid)` | Legacy account ownership RPC | Retire/disable for team membership; never a team grant. |
| `update_updated_at_column()` | Generic timestamps trigger | Restrict direct execute; trigger only. |
| `clear_carrybee_first_password_change()` | Auth password-hash trigger | Keep trigger-only; only a real Auth password-hash change clears the gate. |

Other current trigger/internal functions, not `SECURITY DEFINER` unless explicitly listed above, are `enforce_account_identity_columns()`, `enforce_profile_privilege_columns()`, `guard_carrybee_legacy_account_move()`, `stamp_conversation_closed_at()`, `stamp_deal_closed_at()`, `sync_carrybee_account_role()`, `update_ai_configs_updated_at()`, `update_ai_knowledge_documents_updated_at()`, `_bcast_cols_for_status(text)`, and `filter_contacts_by_tags(...)` (invoker RPC). They must also be reviewed; in particular, the legacy account-move guard remains unchanged.

### 2.5 Storage buckets and policies

| Bucket | Current policy inventory | Phase 2 owner and decision |
| --- | --- | --- |
| `avatars` | `Users can read their own avatar` (authenticated SELECT), `Users can upload their own avatar` (INSERT), `Users can update their own avatar` (UPDATE), `Users can delete their own avatar` (DELETE). The bucket row is currently marked public; verify direct public-URL behavior as a separate privacy risk. | User-private path `avatars/{auth.uid()}/...`; self-only upload/update/delete. If public serving is retained, it is only for avatar assets and must not be reused for CRM files. |
| `flow-media` | `Members can read flow media` (SELECT), `Members can upload flow media` (INSERT), `Members can update flow media` (UPDATE), `Members can delete flow media` (DELETE); current expressions use legacy account/profile paths and account roles. | Team-owned via its flow/flow-node reference or an immutable team path. Replace account-based checks; object upload/update/delete must prove the flow team and role. |
| `chat-media` | `Members can read chat media` (SELECT), `Members can upload chat media` (INSERT), `Members can update chat media` (UPDATE), `Members can delete chat media` (DELETE); current expressions use legacy account/profile paths and account roles. | Team-owned via conversation/message reference or an immutable team path. Replace account-based checks; no viewer writes; server reads validate conversation/message team. |

Storage buckets are private except the currently-public `avatars` bucket. Storage object rows and policies are Supabase-managed, so they are not included in the 40 `public` application tables above. Storage policy changes require separate cross-team and inactive/password-gate tests.

### 2.6 Server-side service-role write/read paths (RLS bypass inventory)

Service-role clients bypass Postgres RLS. Every path below must authorize the acting user/team and parent ownership in application code before reading or writing; never assume the presence of `team_id` alone makes a service-role operation safe.

| Path/module | Current service-role work | Phase 2 application check required |
| --- | --- | --- |
| `scripts/seed-team.ts` → `carrybee_sync_memberships` | Reads/provisions profiles, teams, memberships; writes the IT provision table and memberships. | Trusted operator only; membership payload is explicit; never changes profile account IDs or CRM data. |
| `src/lib/api-keys/store.ts`, `src/lib/auth/api-context.ts`, `/api/v1/**` | Resolves and touches API keys; API handlers use a service-role database context for contacts, conversations/messages, broadcasts, webhook endpoints. | Resolve key owner, re-check active/password gate on every request, require explicit current team membership and scope, validate parent/team for every query and mutation. |
| `src/app/api/whatsapp/webhook/route.ts` and `src/lib/whatsapp/**` | Verified Meta webhook reads WABA configuration; writes contacts, conversations, messages, status rows, broadcast recipients, flow state/events and media; invokes internal RPCs and event delivery. | Preserve raw-body HMAC signature verification; resolve exact WABA/team mapping; verify all existing/created parent rows against that team before service writes. |
| `src/app/api/whatsapp/config/route.ts` | Service-role access to encrypted WhatsApp config and registration/verification state. | Preserve encryption and admin guards; only explicit super-admin configuration actions; never use account ID as CRM scope. |
| `src/app/api/whatsapp/broadcast/[id]/resume/route.ts`, `src/lib/whatsapp/broadcast-*` | Service-role broadcast/recipient reads/writes, leases, delivery and status updates. | Authenticate caller, require active team lead/member, and prove broadcast, recipient, contact and WABA team before delivery. |
| `src/lib/automations/admin-client.ts`, `src/lib/automations/{engine,meta-send,steps-tree}.ts`, `/api/automations/**` | Reads/writes automation graphs, logs, pending executions, contacts/conversations/messages and sends. | Every trigger and parent ID must be team-validated before execution; no cross-team contact/step/automation joins; viewer sends denied. |
| `src/lib/flows/admin-client.ts`, `src/lib/flows/{engine,meta-send}.ts`, `/api/flows/**` | Reads/writes flows/nodes/runs/events, contacts/conversations/messages and sends; timeout cron uses privileged RPC. | Verify flow/run/conversation/contact team at every stage and service-only RPC; do not trust a client flow ID or cron row alone. |
| `src/lib/ai/admin-client.ts`, `src/lib/ai/auto-reply.ts`, `/api/ai/**` | Reads encrypted AI config/knowledge, runs retrieval, writes AI messages and usage logs. | Require authorized team/conversation first; ensure retrieval and writes cannot cross team; preserve encryption and per-conversation reply limits. |
| `/api/quick-replies/**` | Service-role CRUD for quick replies. | Bind to selected team; verify caller's team role on read/write; viewer is read-only. |
| `src/lib/webhooks/deliver.ts`, `/api/v1/webhooks/**` | Reads webhook endpoint secrets, writes delivery/failure state and calls `record_webhook_failure`. | Validate team endpoint ownership, keep HMAC secret encrypted, restrict failure RPC, and ensure event payloads contain only that team's data. |
| Account/admin routes (`/api/account/**`, invitation routes) | Legacy account and invitation RPCs may use privileged functions. | Retire/deny team-facing account-member operations; never use the account role or a legacy invitation to create team access or bypass `062`. |

### 2.7 CI inventory assertions

`supabase/ci/verify-schema.sql` lists all 40 current application tables above and fails if any is missing, has RLS disabled, or has zero policies. Service-only tables use explicit `false` policies for `anon` and `authenticated` rather than relying on a missing policy; service-role access remains unchanged. Add every future application table to both this assertion and the inventory before using it.

## 3. Required RLS and application behavior tests

Implement these as transactional database behavior tests in `supabase/ci/behavior.sql` using real `authenticated` role sessions and JWT claims. Each assertion must fail CI on an unexpected result. Include corresponding route/RPC tests where application code can bypass direct PostgREST access.

1. **Cross-team read denial:** a user assigned to Team A cannot select Team B contacts, conversations, messages, pipelines, stages, deals, or their child rows, including by querying child tables directly or through joins/RPCs.
2. **Cross-team write denial:** Team A users cannot insert, move, update, delete, tag, note, react, send, or otherwise mutate Team B records. Test forged `team_id`, `account_id`, parent IDs, and assignment IDs on insert/update.
3. **Multi-team users:** a user assigned to A and B can read/write allowed data in both, but cannot see or mutate Team C data; removing one membership immediately removes that team's access.
4. **Deactivated users:** `is_active = false` users cannot read or write any scoped records even if their JWT remains valid, their membership remains, or they have a lead role. Verify reactivation restores only assigned-team permissions.
5. **Role matrix:** cover super-admin global access; team-lead team-local member management and prohibited privilege escalation; member ordinary work without membership management; viewer reads and denied writes.
6. **Forced password change:** users with `force_password_change = true` cannot access data through tables, nested resources, RPCs, server routes, or actions until a real Auth password change clears the gate.
7. **Parent/child consistency and alternate paths:** test orphan/cross-team child references, views, `SECURITY DEFINER` functions, storage objects, service-only RPCs, and application service-role operations.

Fixtures must use at least three teams and distinct users/records per team. Include a user with two memberships, a deactivated user, and each role. Run tests after a clean migration replay; rollback fixture data and temporary grants.

## 4. Rollout gates

- Inventory every table, policy, RPC, view, storage path, and server-side write path; obtain security review of the ownership map and role matrix.
- Implement a reviewed schema migration and update all queries and mutations to preserve team ownership.
- Add schema assertions and the behavioral tests above; require them in CI on a clean database.
- Run migration and authorization tests against a production-like copy with synthetic data before any data migration.
- Do not merge shared accounts until a separately reviewed, explicit audited bypass for the legacy account-move guard exists. Keep that bypass transaction-local and limited to the approved merge migration. This Phase 2 plan does not authorize that bypass.
- Keep production merchant/customer data disabled until all tests pass and the owner signs off on the rollout.
