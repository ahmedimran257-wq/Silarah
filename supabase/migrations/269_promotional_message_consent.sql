-- Silarah — express consent for promotional messages (CASL)
--
-- Canada's anti-spam law requires express consent before sending commercial
-- electronic messages. Staff push campaigns are promotional, so they now
-- reach a member only when that member opted in, or — outside Canada, where
-- the existing behaviour is kept — has not opted out. Transactional and
-- account notifications are unaffected.

ALTER TABLE public.notification_prefs
  ADD COLUMN IF NOT EXISTS promotional_messages boolean;

COMMENT ON COLUMN public.notification_prefs.promotional_messages IS
  'Member choice for offers and announcements. NULL means no choice yet: treated as opted out in Canada (CASL) and opted in elsewhere.';

CREATE OR REPLACE FUNCTION private.has_promotional_consent(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT np.promotional_messages FROM public.notification_prefs np
     WHERE np.user_id = p_user_id),
    (SELECT upper(coalesce(u.country_code, '')) NOT IN ('CA', 'CAN')
     FROM public.users u WHERE u.id = p_user_id),
    false
  );
$$;

REVOKE ALL ON FUNCTION private.has_promotional_consent(uuid)
  FROM PUBLIC, anon, authenticated;

DO $migration$
DECLARE v_original text; v_updated text;
  v_anchor constant text := E'      AND p.visibility = ''visible''\n';
BEGIN
  SELECT replace(pg_get_functiondef(
    'public.admin_queue_push_campaign(uuid)'::regprocedure
  ), E'\r\n', E'\n') INTO v_original;
  IF position(v_anchor IN v_original) = 0 THEN
    RAISE EXCEPTION 'campaign_consent_anchor_missing';
  END IF;
  v_updated := replace(v_original, v_anchor,
    v_anchor || E'      AND private.has_promotional_consent(u.id)\n');
  EXECUTE v_updated;
END;
$migration$;

NOTIFY pgrst, 'reload schema';
