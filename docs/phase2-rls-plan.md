# Phase 2: Team-scoped RLS plan

> **Not implemented. Do not use production merchant/customer data until this plan is implemented and its database behavior tests pass.** Phase 1's `team_members` and CarryBee roles do not currently scope CRM records to teams. Existing account-level authorization is not a substitute for team isolation.

This document is a design and test checklist only. It does not authorize a shared-account migration or loosen the legacy account-move guard.

## 1. Data surfaces to scope

There is no dedicated `merchants` table in the current schema; merchant/customer records are represented by `contacts`. Audit every table and RPC that can reveal or mutate merchant data, including:

- **Primary records:** `contacts`, `conversations`, `messages`, `pipelines`, `pipeline_stages`, and `deals`.
- **Contact/conversation children:** `contact_tags`, `contact_custom_values`, `contact_notes`, and `message_reactions`.
- **Pipeline children and CRM-linked activity:** deals and any future deal history, attachments, or activity tables.
- **Other team-owned business data:** `tags`, `custom_fields`, `broadcasts`, `broadcast_recipients`, `automations`, `automation_steps`, `automation_logs`, `automation_pending_executions`, `flows`, `flow_nodes`, `flow_runs`, `flow_run_events`, `quick_replies`, and account-owned WhatsApp configuration/templates where team ownership is intended.
- **Non-CRM authorization surfaces:** profiles, team membership, invitations, API keys, presence, AI configuration/knowledge, and notifications. Review each for deliberate account-wide, team-scoped, or user-private semantics rather than inheriting current account behavior by accident.

For every table, record its owning team relationship and policy model. Prefer a direct, constrained `team_id` on top-level records where that relationship is first-class; enforce child access through a safe parent join or immutable propagated team key. Reject writes where a child row's team disagrees with its parent. Review views, RPCs, `SECURITY DEFINER` functions, storage policies, service-role code paths, and server-side API queries as part of the same threat boundary.

## 2. Proposed role-to-access contract

Team assignment must come from `team_members`; the legacy `account_role` is compatibility data and must not grant cross-team access. Apply the same checks to reads and writes, including `USING` and `WITH CHECK` conditions.

| Identity | Scope | Proposed access |
| --- | --- | --- |
| `super_admin` | All teams | Read and manage all team-owned CRM data and team assignments; privileged global actions remain explicitly guarded and audited. |
| `team_lead` | Only teams where the user is an active `team_lead` | Read and operate on those teams' CRM data; manage ordinary members only within those teams; cannot grant super-admin or team-lead privileges. |
| `member` | Only teams where the user has an active membership | Work with CRM records in assigned teams according to the product's agent permissions; cannot manage team membership or act in unassigned teams. |
| `viewer` | Only teams where the user has an active membership | Read assigned-team records only; deny inserts, updates, deletes, sends, and other mutations. |

`is_active = false` and `force_password_change = true` must deny all authenticated data access regardless of role. Multi-team users receive the union of their explicitly assigned team scopes, never an account-wide union. Decide and document how a user's global `carrybee_role` and per-team `role_in_team` interact before authorizing implementation; do not silently promote a member across every team based on a global field.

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
- Do not merge shared accounts until a separately reviewed, explicit audited bypass for the legacy account-move guard exists. Keep that bypass transaction-local and limited to the approved merge migration.
- Keep production merchant/customer data disabled until all tests pass and the owner signs off on the rollout.
