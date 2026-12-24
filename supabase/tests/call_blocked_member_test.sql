-- Rollback test: calling someone who blocked you, from an old call in the
-- Calls tab (docs/voice_calling_spec.md 8, 12.5). STAGING only, same runner.
BEGIN;

CREATE TEMP TABLE t_results (n serial, name text, ok boolean, detail text) ON COMMIT DROP;

CREATE FUNCTION pg_temp.ok(p_name text, p_ok boolean, p_detail text DEFAULT NULL)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO t_results(name, ok, detail) VALUES (p_name, coalesce(p_ok, false), p_detail);
$$;

CREATE FUNCTION pg_temp.svc(p_sql text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims', '{"role":"service_role"}', true);
  PERFORM set_config('role', 'service_role', true);
  EXECUTE p_sql INTO v;
  PERFORM set_config('role', 'postgres', true);
  RETURN v;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('role', 'postgres', true);
  RETURN jsonb_build_object('error', SQLSTATE, 'message', SQLERRM);
END $$;

CREATE FUNCTION pg_temp.usr(p_user uuid, p_sql text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  PERFORM set_config('role', 'authenticated', true);
  EXECUTE p_sql INTO v;
  PERFORM set_config('role', 'postgres', true);
  RETURN v;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('role', 'postgres', true);
  RETURN jsonb_build_object('error', SQLSTATE, 'message', SQLERRM);
END $$;

CREATE FUNCTION pg_temp.member(p_id uuid, p_gender text, p_first text, p_premium boolean)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO auth.users(id, aud, role, email, email_confirmed_at, created_at, updated_at,
    raw_app_meta_data, raw_user_meta_data)
  VALUES (p_id, 'authenticated', 'authenticated',
    'vcqa.' || right(p_id::text, 4) || '@gmail.com', now(), now(), now(), '{}', '{}');
  INSERT INTO public.users(id, email, gender, country_code, timezone,
    subscription_status, subscription_expires_at)
  VALUES (p_id, 'vcqa.' || right(p_id::text, 4) || '@gmail.com', p_gender, 'IN', 'Asia/Kolkata',
    CASE WHEN p_premium THEN 'active' ELSE 'none' END,
    CASE WHEN p_premium THEN now() + interval '30 days' END);
  INSERT INTO public.profiles(user_id, first_name, last_name, date_of_birth, gender,
    country_code, visibility, onboarding_completed, city_id)
  VALUES (p_id, p_first, 'Qatest', date '1995-01-01', p_gender, 'IN', 'visible', true, (SELECT c.id FROM public.cities c JOIN public.regions r ON r.id = c.region_id WHERE upper(r.country_code) = 'IN' ORDER BY c.id LIMIT 1));
  INSERT INTO public.notification_prefs(user_id, quiet_start, quiet_end)
  VALUES (p_id, time '00:00', time '00:00')
  ON CONFLICT (user_id) DO UPDATE SET quiet_start = time '00:00', quiet_end = time '00:00';
  INSERT INTO public.user_fcm_tokens(user_id, device_id, fcm_token, platform)
  VALUES (p_id, 'vcqa-' || replace(p_id::text, '-', ''), 'vcqa-token-' || p_id, 'android')
  ON CONFLICT (user_id, device_id) DO NOTHING;
  INSERT INTO private.call_device_capabilities(user_id, device_id, can_ring)
  VALUES (p_id, 'vcqa-' || replace(p_id::text, '-', ''), true)
  ON CONFLICT (user_id, device_id) DO UPDATE SET can_ring = true;
END $$;

CREATE FUNCTION pg_temp.match(p_a uuid, p_b uuid) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid;
BEGIN
  INSERT INTO public.matches(user_a, user_b, status, guardian_approved)
  VALUES (p_a, p_b, 'active', true) RETURNING id INTO v;
  RETURN v;
END $$;

DO $$
BEGIN
  UPDATE private.call_settings SET calls_enabled = true, monthly_cap_minutes = 100000,
    auto_cap_minutes = NULL, auto_cap_at = NULL, calling_consent_version = NULL;
END $$;

DO $$
DECLARE
  m1 uuid := '00000000-0000-4000-8000-000000110001'; -- man, Premium
  w1 uuid := '00000000-0000-4000-8000-000000110002'; -- woman: blocks him later
  k uuid; rid uuid; r jsonb; n integer;
BEGIN
  PERFORM pg_temp.member(m1, 'male', 'Arif', true);
  PERFORM pg_temp.member(w1, 'female', 'Sana', false);
  k := pg_temp.match(m1, w1);

  -- They talked before.
  r := pg_temp.svc(format('SELECT public.call_service_request(%L, %L)', m1, k));
  rid := (r->>'request_id')::uuid;
  PERFORM pg_temp.svc(format('SELECT public.call_service_accept(%L, %L, NULL)', w1, rid));
  UPDATE private.call_sessions SET status = 'ended', both_joined_at = accepted_at, ended_at = now()
  WHERE request_id = rid;
  PERFORM pg_temp.svc(format('SELECT public.call_service_settle(%L, 90, %L)', rid, 'test'));
  r := pg_temp.usr(m1, 'SELECT jsonb_agg(to_jsonb(l)) FROM public.get_my_call_log() l');
  PERFORM pg_temp.ok('before the block: her name and id in his Calls tab',
    r->0->>'other_first_name' = 'Sana' AND (r->0->>'other_user_id')::uuid = w1, (r->0)::text);

  r := pg_temp.usr(m1, 'SELECT to_jsonb(l) FROM public.get_my_call_log_v2() l');
  PERFORM pg_temp.ok('active match allows call back', (r->>'match_active')::boolean
    AND r->>'outcome' = 'answered' AND NOT (r ? 'reason'), r::text);
  PERFORM pg_temp.ok('no anonymous history access', NOT has_function_privilege('anon',
    'public.get_my_call_log_v2(text,text,timestamptz,uuid,integer,uuid)', 'execute'));

  -- She blocks him.
  INSERT INTO public.blocks(blocker_id, blocked_id) VALUES (w1, m1);
  r := pg_temp.usr(m1, 'SELECT jsonb_agg(to_jsonb(l)) FROM public.get_my_call_log() l');
  PERFORM pg_temp.ok('his old call shows "Member unavailable": no name, no id (no photo, no call back)',
    (r->0->>'member_unavailable')::boolean AND r->0->>'other_user_id' IS NULL
    AND r->0->>'other_first_name' = 'Silarah member' AND r->0->>'outcome' = 'answered', (r->0)::text);
  SELECT count(*) INTO n FROM private.call_requests;
  r := pg_temp.svc(format('SELECT public.call_service_request(%L, %L)', m1, k));
  PERFORM pg_temp.ok('calling her anyway (an old screen): refused, she is never rung',
    r->>'outcome' = 'not_allowed' AND (SELECT count(*) FROM private.call_requests) = n, r::text);
  r := pg_temp.usr(m1, format('SELECT public.propose_call_plan(%L, now() + interval ''1 hour'')', k));
  PERFORM pg_temp.ok('planning a call with her: refused', r->>'outcome' = 'not_allowed', r::text);
  r := pg_temp.usr(w1, 'SELECT jsonb_agg(to_jsonb(l)) FROM public.get_my_call_log() l');
  PERFORM pg_temp.ok('her Calls tab shows him as unavailable too',
    (r->0->>'member_unavailable')::boolean AND r->0->>'other_user_id' IS NULL, (r->0)::text);
  r := pg_temp.svc(format('SELECT public.call_service_missed_push(%L)', rid));
  PERFORM pg_temp.ok('no missed-call notification across a block', NOT (r->>'send')::boolean, r::text);
  r := pg_temp.usr(m1, 'SELECT to_jsonb(l) FROM public.get_my_call_log_v2() l');
  PERFORM pg_temp.ok('blocked peers stay masked and cannot call', NOT (r->>'match_active')::boolean
    AND (r->>'member_unavailable')::boolean AND r->>'other_user_id' IS NULL, r::text);
  DELETE FROM public.blocks WHERE blocker_id = w1 AND blocked_id = m1;
  -- Exercise terminal signals on the same synthetic request in isolation.
  BEGIN
    DELETE FROM private.call_sessions WHERE request_id = rid;
    UPDATE private.call_requests SET status = 'missed', reason = 'timeout', delivered_at = NULL
    WHERE id = rid;
    r := pg_temp.usr(m1, 'SELECT to_jsonb(l) FROM public.get_my_call_log_v2() l');
    PERFORM pg_temp.ok('no delivery confirmation', r->>'outcome' = 'unreachable', r::text);
    r := pg_temp.usr(w1, 'SELECT to_jsonb(l) FROM public.get_my_call_log_v2() l');
    PERFORM pg_temp.ok('recipient still sees missed', r->>'outcome' = 'missed', r::text);
    UPDATE private.call_requests SET delivered_at = now() WHERE id = rid;
    r := pg_temp.usr(m1, 'SELECT to_jsonb(l) FROM public.get_my_call_log_v2() l');
    PERFORM pg_temp.ok('delivered timeout is no answer', r->>'outcome' = 'no_answer', r::text);
    UPDATE private.call_requests SET reason = 'no_device', delivered_at = NULL WHERE id = rid;
    r := pg_temp.usr(m1, 'SELECT to_jsonb(l) FROM public.get_my_call_log_v2() l');
    PERFORM pg_temp.ok('unreachable device', r->>'outcome' = 'unreachable', r::text);
    UPDATE private.call_requests SET status = 'declined', reason = 'declined' WHERE id = rid;
    r := pg_temp.usr(m1, 'SELECT to_jsonb(l) FROM public.get_my_call_log_v2() l');
    PERFORM pg_temp.ok('decline stays private', r->>'outcome' = 'no_answer', r::text);
    UPDATE public.matches SET status = 'closed' WHERE id = k;
    r := pg_temp.usr(m1, format('SELECT to_jsonb(l) FROM public.get_my_call_log_v2(p_other_user_id => %L) l', w1));
    PERFORM pg_temp.ok('ended match keeps history only', NOT (r->>'match_active')::boolean
      AND NOT (r->>'member_unavailable')::boolean AND (r->>'match_id')::uuid = k, r::text);
  END;

END $$;

SELECT '1..' || count(*) FROM t_results;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM t_results ORDER BY n;
SELECT n, ok, name, detail FROM t_results ORDER BY n;
ROLLBACK;
