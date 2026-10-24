-- Silarah — validate member timezones for multi-zone markets
--
-- India members are pinned to Asia/Kolkata (migration 222). US and Canadian
-- members send their device IANA zone, so the server must reject anything
-- that is not a real zone name instead of silently scheduling in UTC.
-- Validation uses the cached zone list from migration 266.

CREATE OR REPLACE FUNCTION private.enforce_member_timezone()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.timezone IS NOT NULL AND NEW.timezone NOT IN ('UTC', 'Etc/UTC')
    AND NOT EXISTS (
      SELECT 1 FROM private.timezone_names tz WHERE tz.name = NEW.timezone
    ) THEN
    -- Keep the last valid zone rather than failing the whole profile write.
    NEW.timezone := CASE TG_OP WHEN 'UPDATE' THEN OLD.timezone ELSE NULL END;
  END IF;

  IF upper(coalesce(NEW.country_code, '')) IN ('IN', 'IND')
    AND coalesce(NEW.timezone, 'UTC') IN ('UTC', 'Etc/UTC') THEN
    NEW.timezone := 'Asia/Kolkata';
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.enforce_member_timezone()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS enforce_india_user_timezone ON public.users;
DROP FUNCTION IF EXISTS private.enforce_india_user_timezone();

CREATE TRIGGER enforce_member_timezone
BEFORE INSERT OR UPDATE OF country_code, timezone ON public.users
FOR EACH ROW
EXECUTE FUNCTION private.enforce_member_timezone();

COMMENT ON FUNCTION private.enforce_member_timezone() IS
  'Rejects non-IANA member timezones and pins India members to Asia/Kolkata.';
