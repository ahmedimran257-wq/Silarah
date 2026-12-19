-- Staging only. Roll back every test account, session, gift, audit entry and notification.
-- Tests the installed admin RPCs under simulated database roles. This does not
-- exercise staff browser authentication or send an actual push notification.
BEGIN;
DO $guard$ BEGIN
  IF NOT EXISTS(SELECT FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
    AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'Requires staging'; END IF;
END $guard$;

SET LOCAL statement_timeout='30s';
CREATE TEMP TABLE t_results (n serial, name text, ok boolean, detail text) ON COMMIT DROP;

CREATE FUNCTION pg_temp.ok(p_name text, p_ok boolean, p_detail text DEFAULT NULL)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO t_results(name, ok, detail) VALUES (p_name, coalesce(p_ok, false), p_detail);
$$;

CREATE FUNCTION pg_temp.as_user(p_user uuid, p_sql text, p_staff boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v jsonb;
BEGIN
  PERFORM set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated')
     || CASE WHEN p_staff THEN jsonb_build_object('aal', 'aal2', 'session_id', p_user) ELSE '{}'::jsonb END)::text,
    true);
  PERFORM set_config('role', 'authenticated', true);
  EXECUTE p_sql INTO v;
  PERFORM set_config('role', 'postgres', true);
  RETURN v;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('role', 'postgres', true);
  RETURN jsonb_build_object('error', SQLSTATE, 'message', SQLERRM);
END $$;

CREATE FUNCTION pg_temp.staff(p_id uuid, p_role text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO auth.users(id, aud, role, email, email_confirmed_at, created_at, updated_at,
    raw_app_meta_data, raw_user_meta_data)
  VALUES (p_id, 'authenticated', 'authenticated',
    'vcstaff.' || right(p_id::text, 12) || '@silarah.test', now(), now(), now(), '{}', '{}');
  INSERT INTO auth.sessions(id, user_id, created_at, updated_at, aal)
  VALUES (p_id, p_id, now(), now(), 'aal2');
  INSERT INTO public.admin_memberships(user_id, role, status) VALUES (p_id, p_role, 'active');
END $$;

CREATE FUNCTION pg_temp.member(p_id uuid, p_gender text, p_first text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO auth.users(id, aud, role, email, email_confirmed_at, created_at, updated_at,
    raw_app_meta_data, raw_user_meta_data)
  VALUES (p_id, 'authenticated', 'authenticated',
    'vcqa.' || right(p_id::text, 12) || '@staging.silarah.invalid', now(), now(), now(), '{}', '{}');
  INSERT INTO public.users(id, email, gender, country_code, timezone, subscription_status)
  VALUES (p_id, NULL, p_gender, 'IN', 'Asia/Kolkata', 'none');
  INSERT INTO public.profiles(user_id, first_name, last_name, date_of_birth, gender,
    country_code, visibility, onboarding_completed, city_id)
  VALUES (p_id, p_first, 'Qatest', date '1995-01-01', p_gender, 'IN', 'visible', true,
    (SELECT c.id FROM public.cities c JOIN public.regions r ON r.id = c.region_id
     WHERE upper(r.country_code) = 'IN' ORDER BY c.id LIMIT 1));
END $$;

DO $qa$
DECLARE
  super_id uuid:=gen_random_uuid();
  mod_id uuid:=gen_random_uuid();
  member_id uuid:=gen_random_uuid();
  issued jsonb;
  locale text;
  action_sql text;
  new_copy text[];
  duration integer:=0;
BEGIN
  PERFORM pg_temp.staff(super_id,'super_admin');
  PERFORM pg_temp.staff(mod_id,'moderator');
  PERFORM pg_temp.member(member_id,'male','Example');
  action_sql:=format('select to_jsonb(public.admin_grant_test_premium(%L,3,null))',member_id);
  PERFORM pg_temp.ok('member denied', pg_temp.as_user(member_id,action_sql)->>'error'='42501');
  PERFORM pg_temp.ok('moderator denied', pg_temp.as_user(mod_id,action_sql,true)->>'error'='42501');
  PERFORM pg_temp.ok('without 2FA denied',pg_temp.as_user(super_id,action_sql,false)->>'error'='42501');
  PERFORM pg_temp.ok('reject 8 days',pg_temp.as_user(super_id,format('select to_jsonb(public.admin_grant_test_premium(%L,8,null))',member_id),true)->>'error'='22023');
  PERFORM pg_temp.ok('reject zero days',pg_temp.as_user(super_id,format('select to_jsonb(public.admin_grant_test_premium(%L,0,null))',member_id),true)->>'error'='22023');
  UPDATE public.users SET is_banned=true WHERE id=member_id;
  PERFORM pg_temp.ok('banned member denied',pg_temp.as_user(super_id,action_sql,true)->>'error'='P0001');
  UPDATE public.users SET is_banned=false WHERE id=member_id;
  PERFORM pg_temp.ok('no invalid grants', NOT public.has_active_premium(member_id));
  FOREACH locale IN ARRAY ARRAY['en','hi','ur','ar','de','fr','bn','ms','tr','id'] LOOP
    duration:=1+duration%7;
    UPDATE public.users SET preferred_language=locale WHERE id=member_id;
    new_copy:=private.staff_gift_copy(locale,duration);
    issued:=pg_temp.as_user(super_id,format('select to_jsonb(public.admin_grant_test_premium(%L,%s,null))',member_id,duration),true);
    PERFORM pg_temp.ok('grant '||locale, jsonb_typeof(issued)='string' AND public.has_active_premium(member_id));
    PERFORM pg_temp.ok('replacement '||locale, (SELECT count(*)=1 AND bool_and(expires_at=now()+make_interval(days=>duration)) FROM private.test_premium_grants WHERE user_id=member_id AND revoked_at IS NULL));
    PERFORM pg_temp.ok('notice '||locale, EXISTS(SELECT FROM public.notifications WHERE user_id=member_id AND type='premium_granted' AND deep_link='silarah://subscription' AND title=new_copy[1] AND body=new_copy[2]));
  END LOOP;
  PERFORM pg_temp.ok('one alert per grant',(SELECT count(*)=10 AND count(DISTINCT title)=10 FROM public.notifications WHERE user_id=member_id AND type='premium_granted'));
  PERFORM pg_temp.ok('super admin audit',(SELECT count(*)=10 FROM public.admin_audit_log WHERE admin_id=super_id AND target_user_id=member_id AND action_type='test_premium_granted'));
  PERFORM pg_temp.ok('moderator revoke denied',pg_temp.as_user(mod_id,format('select to_jsonb(public.admin_revoke_test_premium(%L))',member_id),true)->>'error'='42501');
  PERFORM pg_temp.ok('gift removed',pg_temp.as_user(super_id,format('select to_jsonb(public.admin_revoke_test_premium(%L))',member_id),true)='1'::jsonb);
  PERFORM pg_temp.ok('free after removal',NOT public.has_active_premium(member_id));
  PERFORM pg_temp.ok('revocation audit',(SELECT count(*)=1 FROM public.admin_audit_log WHERE admin_id=super_id AND target_user_id=member_id AND action_type='test_premium_revoked'));
  PERFORM pg_temp.ok('no billing change',(SELECT subscription_status='none' FROM public.users WHERE id=member_id));
END $qa$;
SELECT count(*) FILTER (WHERE ok) passed,count(*) total,array_agg(name) FILTER(WHERE NOT ok) failures FROM t_results;
ROLLBACK;
