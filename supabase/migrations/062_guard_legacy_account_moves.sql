-- Legacy account invitation redemption is SECURITY DEFINER and historically
-- changes profiles.account_id. CarryBee members must not be moved by that
-- inherited flow; only an explicitly provisioned CarryBee super admin may use
-- it while we finish replacing this surface.
--
-- Phase 2 will need to merge profiles into the shared account. That migration
-- must use a separate, explicit, audited bypass (for example a transaction-local
-- setting checked here and set only inside the approved merge migration). Do
-- not loosen or disable this guard in the meantime.
CREATE OR REPLACE FUNCTION public.guard_carrybee_legacy_account_move()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF OLD.account_id IS DISTINCT FROM NEW.account_id
     AND OLD.carrybee_role <> 'super_admin'
  THEN
    RAISE EXCEPTION 'CarryBee-managed users cannot change accounts through legacy invitations'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.guard_carrybee_legacy_account_move() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.guard_carrybee_legacy_account_move() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS carrybee_legacy_account_move_guard ON public.profiles;
CREATE TRIGGER carrybee_legacy_account_move_guard
  BEFORE UPDATE OF account_id ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.guard_carrybee_legacy_account_move();

-- Rollback:
-- DROP TRIGGER IF EXISTS carrybee_legacy_account_move_guard ON public.profiles;
-- DROP FUNCTION IF EXISTS public.guard_carrybee_legacy_account_move();
