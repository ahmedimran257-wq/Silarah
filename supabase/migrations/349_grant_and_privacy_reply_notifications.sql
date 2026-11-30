-- Tell members when staff act for them (30 Nov 2026, owner's device test):
--   * Premium given from the admin panel arrived silently. The member now
--     gets a notification (push and the in-app list) saying how long it lasts.
--   * A reply to a privacy request (Settings -> Privacy requests) arrived
--     silently. The member now gets a notification, and the app shows a dot
--     on the Settings gear and on Privacy requests until the reply is opened
--     (privacy_requests.member_seen_at, set by mark_my_privacy_requests_seen).

ALTER TABLE public.privacy_requests ADD COLUMN IF NOT EXISTS member_seen_at timestamptz;

CREATE OR REPLACE FUNCTION public.admin_grant_test_premium(p_user_id uuid, p_days integer, p_note text DEFAULT NULL::text)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_expires timestamptz;
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin']) THEN
    RAISE EXCEPTION 'Super admin authorization required' USING ERRCODE = '42501';
  END IF;
  IF p_days IS NULL OR p_days NOT BETWEEN 1 AND 7 THEN
    RAISE EXCEPTION 'Test Premium lasts 1 to 7 days; grant again to extend' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.users WHERE id = p_user_id AND deletion_status = 'active' AND coalesce(is_banned, false) = false) THEN
    RAISE EXCEPTION 'Only an active, unbanned member can receive test Premium' USING ERRCODE = 'P0001';
  END IF;
  UPDATE private.test_premium_grants SET revoked_at = now()
  WHERE user_id = p_user_id AND revoked_at IS NULL AND expires_at > now();
  INSERT INTO private.test_premium_grants(batch_id, user_id, starts_at, expires_at)
  VALUES ('device-test-staff-' || replace(gen_random_uuid()::text, '-', ''), p_user_id, now(), now() + make_interval(days => p_days))
  RETURNING expires_at INTO v_expires;
  PERFORM private.sync_incognito_entitlement(p_user_id);
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, target_user_id, details)
  VALUES (auth.uid(), public.current_admin_role(), 'test_premium_granted', p_user_id,
          jsonb_build_object('days', p_days, 'expires_at', v_expires, 'note', nullif(trim(coalesce(p_note, '')), '')));
  -- 349: tell the member.
  PERFORM public.queue_notification(
    p_user_id,
    'premium_granted',
    'You have Silarah Premium',
    CASE WHEN p_days = 1 THEN 'The Silarah team gave you 1 day of Premium. All Premium features are unlocked.'
         ELSE format('The Silarah team gave you %s days of Premium. All Premium features are unlocked.', p_days) END,
    'silarah://subscription');
  RETURN v_expires;
END;
$function$;

CREATE OR REPLACE FUNCTION public.review_privacy_request(p_id uuid, p_status text, p_response text, p_expected_updated_at timestamp with time zone)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_before public.privacy_requests%ROWTYPE;
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin','support']) THEN RAISE EXCEPTION 'privacy_staff_required'; END IF;
  IF p_status IS NULL OR p_status NOT IN ('reviewing','resolved') OR p_response IS NULL
    OR char_length(trim(p_response)) NOT BETWEEN 10 AND 2000 THEN RAISE EXCEPTION 'response_required'; END IF;
  SELECT * INTO v_before FROM public.privacy_requests WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'privacy_request_missing'; END IF;
  -- Repeating the exact completed action is harmless, including a network retry.
  IF v_before.status = p_status AND v_before.response = trim(p_response) THEN RETURN; END IF;
  IF p_expected_updated_at IS NULL OR v_before.updated_at <> p_expected_updated_at THEN RAISE EXCEPTION 'privacy_request_changed_reload'; END IF;
  IF v_before.status = 'resolved' THEN RAISE EXCEPTION 'privacy_request_already_resolved'; END IF;
  UPDATE public.privacy_requests SET status = p_status, response = trim(p_response), updated_at = clock_timestamp(),
    resolved_at = CASE WHEN p_status = 'resolved' THEN now() ELSE NULL END WHERE id = p_id;
  INSERT INTO private.privacy_request_events(request_id, actor_id, from_status, to_status)
  VALUES (p_id, auth.uid(), v_before.status, p_status);
  -- 340: the response text stays on the request; the log records the decision.
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, target_user_id, details)
  VALUES (auth.uid(), public.current_admin_role(), 'privacy_request_reviewed', v_before.user_id,
          jsonb_build_object('request_id', p_id, 'kind', v_before.kind,
                             'from', v_before.status, 'to', p_status,
                             'late', now() > v_before.due_at));
  -- 349: tell the member a reply is waiting (the text itself stays in the app).
  PERFORM public.queue_notification(
    v_before.user_id,
    'privacy_request_update',
    CASE WHEN p_status = 'resolved' THEN 'Your privacy request is complete'
         ELSE 'We are working on your privacy request' END,
    'Open Settings, then Privacy requests, to read our reply.',
    'silarah://notifications');
END;
$function$;

-- How many privacy requests have a reply the member has not opened yet.
CREATE OR REPLACE FUNCTION public.my_unseen_privacy_replies()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT count(*)::integer
  FROM public.privacy_requests r
  WHERE r.user_id = auth.uid()
    AND r.response IS NOT NULL
    AND r.status IN ('reviewing', 'resolved')
    AND (r.member_seen_at IS NULL OR r.member_seen_at < r.updated_at);
$function$;

-- Called when the member opens Privacy requests.
CREATE OR REPLACE FUNCTION public.mark_my_privacy_requests_seen()
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  UPDATE public.privacy_requests r
     SET member_seen_at = clock_timestamp()
   WHERE r.user_id = auth.uid()
     AND r.response IS NOT NULL
     AND (r.member_seen_at IS NULL OR r.member_seen_at < r.updated_at);
$function$;

REVOKE ALL ON FUNCTION public.my_unseen_privacy_replies() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.mark_my_privacy_requests_seen() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_unseen_privacy_replies() TO authenticated;
GRANT EXECUTE ON FUNCTION public.mark_my_privacy_requests_seen() TO authenticated;
