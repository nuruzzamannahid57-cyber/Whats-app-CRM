-- Bengali is intentionally unavailable until a complete translated message
-- catalogue is shipped. Normalize any prior preference and reject it going
-- forward; app runtime locale resolution also falls back to English.
UPDATE public.profiles
SET preferred_locale = 'en'
WHERE preferred_locale = 'bn';

ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS profiles_preferred_locale_check,
  ADD CONSTRAINT profiles_preferred_locale_check
    CHECK (preferred_locale IN ('en', 'ko', 'pt', 'es'));

-- Rollback (only after restoring a Bengali catalogue in the app):
-- ALTER TABLE public.profiles DROP CONSTRAINT IF EXISTS profiles_preferred_locale_check;
-- ALTER TABLE public.profiles ADD CONSTRAINT profiles_preferred_locale_check
--   CHECK (preferred_locale IN ('en', 'bn', 'ko', 'pt', 'es'));
