-- Phase 2 Stage 1 inventory hardening.
--
-- These three tables are intentionally service-role-only. Previously their
-- RLS posture depended on the absence of any browser policy, which is
-- deny-by-default but invisible to an inventory assertion. Explicit false
-- policies make that contract auditable without granting access or changing
-- service_role behavior (service_role bypasses RLS as before).

DROP POLICY IF EXISTS phase2_browser_deny ON public.automation_pending_executions;
CREATE POLICY phase2_browser_deny
  ON public.automation_pending_executions
  FOR ALL
  TO anon, authenticated
  USING (false)
  WITH CHECK (false);

DROP POLICY IF EXISTS phase2_browser_deny ON public.carrybee_user_provisions;
CREATE POLICY phase2_browser_deny
  ON public.carrybee_user_provisions
  FOR ALL
  TO anon, authenticated
  USING (false)
  WITH CHECK (false);

DROP POLICY IF EXISTS phase2_browser_deny ON public.pending_message_statuses;
CREATE POLICY phase2_browser_deny
  ON public.pending_message_statuses
  FOR ALL
  TO anon, authenticated
  USING (false)
  WITH CHECK (false);
