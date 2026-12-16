-- Clock, role, delivery and resolution checks. No persistent cases.
BEGIN;
-- A fresh local CI database has no worker URL and no staging mail default.
-- Reproduce the hold for this transaction only. Keep the hosted guard below.
DO $local$
BEGIN
  IF NOT EXISTS (SELECT FROM vault.secrets WHERE name='silarah_supabase_url')
     AND nullif(current_setting('app.supabase_url',true),'') IS NULL
     AND NOT EXISTS (SELECT FROM pg_attribute WHERE attrelid='private.staff_alert_emails'::regclass
                       AND attname='sandboxed_at' AND atthasdef) THEN
    ALTER TABLE private.staff_alert_emails ALTER COLUMN sandboxed_at SET DEFAULT now();
  END IF;
END $local$;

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




DO $test$
DECLARE
 staff uuid:=gen_random_uuid(); other_staff uuid:=gen_random_uuid();
 a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); ref_a uuid; mail uuid:=gen_random_uuid();
 thread uuid; msg uuid; r jsonb; n bigint; clock_m int; report_at timestamptz;
BEGIN
 IF NOT EXISTS (SELECT FROM pg_attribute WHERE attrelid='private.staff_alert_emails'::regclass
   AND attname='sandboxed_at' AND atthasdef) THEN RAISE EXCEPTION 'staging only'; END IF;
 PERFORM pg_temp.staff(staff,'moderator');
 PERFORM pg_temp.staff(other_staff,'support');
 PERFORM pg_temp.member(a,'female','Firstqa');
 PERFORM pg_temp.member(b,'male','Secondqa');
 PERFORM pg_temp.ok('guarded clock enabled',EXISTS(SELECT FROM cron.job WHERE jobname='safety_watch_5m'
   AND active AND schedule='*/5 * * * *' AND command LIKE '%run_guarded_sql%'));
 PERFORM pg_temp.ok('private clock and tables unavailable to members',
   NOT has_function_privilege('authenticated','private.safety_tick()','EXECUTE') AND
   NOT has_table_privilege('authenticated','private.safety_watch','SELECT') AND
   NOT has_function_privilege('anon','public.admin_safety_watch()','EXECUTE'));
 PERFORM pg_temp.ok('staff without MFA denied',pg_temp.as_user(staff,'SELECT public.admin_safety_watch()') ->>'error'='42501');
 PERFORM pg_temp.ok('support denied',pg_temp.as_user(other_staff,'SELECT public.admin_safety_watch()',true)->>'error'='42501');
 r:=pg_temp.as_user(staff,'SELECT public.admin_safety_watch()',true);
 PERFORM pg_temp.ok('moderator can check health and see mail hold',r->>'held'='true',r->>'message');
 INSERT INTO public.reports(reporter_id,reported_user_id,reason,status)
 VALUES(a,b,'harassment','pending') RETURNING id INTO ref_a;
 PERFORM pg_temp.ok('routine case does not page',NOT EXISTS(SELECT FROM private.safety_watch WHERE ref=ref_a));
 UPDATE public.reports SET reason='fake_profile' WHERE id=ref_a;
 PERFORM pg_temp.ok('escalation starts clock at original receipt',EXISTS(
   SELECT FROM private.safety_watch WHERE ref=ref_a AND kind='profile' AND received_at=now()));
 r:=pg_temp.as_user(a,format('SELECT to_jsonb(public.admin_safety_action(''profile'',%L,''acknowledge''))',ref_a));
 PERFORM pg_temp.ok('reporter cannot silence a page',r->>'error'='42501');
 UPDATE private.safety_watch SET received_at=now()-interval '599 seconds' WHERE ref=ref_a;
 PERFORM private.safety_tick();
 PERFORM pg_temp.ok('no premature page',EXISTS(SELECT FROM private.safety_watch WHERE ref=ref_a AND last_minute=0));
 UPDATE private.safety_watch SET received_at=now()-interval '10 minutes' WHERE ref=ref_a;
 PERFORM private.safety_tick();
 PERFORM pg_temp.ok('ten minute reminder',EXISTS(SELECT FROM private.safety_watch WHERE ref=ref_a AND last_minute=10));
 SELECT count(*) INTO n FROM private.staff_alert_emails WHERE alert_key='urgent_profile_report';
 PERFORM private.safety_tick();
 PERFORM pg_temp.ok('replay does not duplicate page',n=(SELECT count(*) FROM private.staff_alert_emails WHERE alert_key='urgent_profile_report'));
 FOR i IN 1..2 LOOP
   r:=pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_safety_action(''profile'',%L,''acknowledge''))',ref_a),true);
   PERFORM pg_temp.ok('acknowledge even on retry',r=to_jsonb(ref_a),r->>'message');
 END LOOP;
 PERFORM pg_temp.ok('one audit record',1=(SELECT count(*) FROM public.admin_audit_log WHERE admin_id=staff AND action_type='safety_acknowledge'));
 UPDATE private.safety_watch SET received_at=now()-interval '20 minutes' WHERE ref=ref_a;
 PERFORM private.safety_tick();
 PERFORM pg_temp.ok('acknowledgement silences early nudges only',EXISTS(SELECT FROM private.safety_watch WHERE ref=ref_a AND last_minute=10));
 r:=pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_safety_action(''profile'',%L,''restricted''))',ref_a),true);
 PERFORM pg_temp.ok('cannot shortcut a decision',r->>'message'='invalid_safety_action');
 UPDATE public.reports SET reason='impersonation' WHERE id=ref_a;
 PERFORM private.safety_tick();
 PERFORM pg_temp.ok('higher severity reopens acknowledgement',EXISTS(SELECT FROM private.safety_watch WHERE ref=ref_a AND last_minute=20 AND acknowledged_at IS NULL));
 UPDATE public.reports SET status='dismissed' WHERE id=ref_a;
 PERFORM pg_temp.ok('decision stops timer',NOT EXISTS(SELECT FROM private.safety_watch WHERE ref=ref_a));
 INSERT INTO public.matches(user_a,user_b,status,guardian_approved) VALUES (b,a,'active',true) RETURNING id INTO thread;
 UPDATE public.users SET subscription_status='active',subscription_expires_at=now()+interval '1 day' WHERE id=b;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',b,'role','authenticated')::text,true);
 INSERT INTO public.messages(match_id,sender_id,receiver_id,content) VALUES(thread,b,a,'synthetic greeting') RETURNING id INTO msg;
 r:=pg_temp.as_user(a,format('SELECT to_jsonb(public.report_chat_message(%L,%L,NULL))',msg,'impersonation'));
 PERFORM pg_temp.ok('message reports are monitored',EXISTS(SELECT FROM private.safety_watch w JOIN public.message_reports mr ON mr.id=w.ref
   WHERE kind='message' AND mr.message_id=msg AND received_at=mr.created_at),r->>'message');
 report_at:=now()-interval '21 minutes';
 FOR i IN 1..2 LOOP
   r:=pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_safety_action(''email'',%L,''register'',%L))',mail,report_at),true);
   PERFORM pg_temp.ok('email intake is idempotent',r=to_jsonb(mail),r->>'message');
 END LOOP;
 PERFORM pg_temp.ok('one queued email and no recipient data',1=(SELECT count(*) FROM private.staff_alert_emails
     WHERE alert_key='urgent_email_report' AND created_at=now() AND sandboxed_at IS NOT NULL AND message NOT LIKE '%@%'));
 PERFORM private.safety_tick();
 PERFORM pg_temp.ok('missed first check goes to twenty minutes directly',EXISTS(SELECT FROM private.safety_watch WHERE ref=mail AND last_minute=20));
 r:=pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_safety_action(''email'',%L,''restricted''))',mail),true);
 PERFORM pg_temp.ok('cannot close an unreviewed email',r->>'message'='invalid_safety_action');
 r:=pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_safety_action(''email'',%L,''acknowledge''))',mail),true);
 FOREACH clock_m IN ARRAY ARRAY[30,60,90,120,150,240] LOOP
   UPDATE private.safety_watch SET received_at=now()-make_interval(mins=>clock_m) WHERE ref=mail;
   SELECT count(*) INTO n FROM private.staff_alert_emails WHERE alert_key='urgent_email_report';
   PERFORM private.safety_tick();
   PERFORM private.safety_tick();
   PERFORM pg_temp.ok('one reminder after acknowledgement at '||clock_m,EXISTS(SELECT FROM private.safety_watch WHERE ref=mail AND last_minute=clock_m)
     AND n+1=(SELECT count(*) FROM private.staff_alert_emails WHERE alert_key='urgent_email_report'));
 END LOOP;
 r:=pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_safety_action(''email'',%L,''restricted''))',mail),true);
 PERFORM pg_temp.ok('email decision stops reminders',NOT EXISTS(SELECT FROM private.safety_watch WHERE ref=mail),r->>'message');
 r:=pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_safety_action(''email'',%L,''register'',now()+interval ''1 hour''))',gen_random_uuid()),true);
 PERFORM pg_temp.ok('cannot delay timer via future receipt',r->>'message'='invalid_receipt');
 DELETE FROM private.job_runs WHERE job_name='safety_watch_5m';
 PERFORM private.check_safety_clock();
 PERFORM pg_temp.ok('missed clock raises an alert',EXISTS(SELECT FROM private.operational_alert_state WHERE alert_key='safety_clock_stalled' AND is_active));
 PERFORM private.run_guarded_sql('safety_watch_5m','SELECT private.safety_tick()',60);
 PERFORM private.check_safety_clock();
 r:=pg_temp.as_user(staff,'SELECT public.admin_safety_watch()',true);
 PERFORM pg_temp.ok('clock recovers and clears warning',r->>'healthy'='true' AND EXISTS(SELECT FROM private.operational_alert_state WHERE alert_key='safety_clock_stalled' AND NOT is_active),r->>'message');
END $test$;
-- Emit TAP for supabase test db and keep the aggregate for staging CLI checks.
SELECT '1..' || count(*) FROM t_results;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM t_results ORDER BY n;
SELECT count(*) FILTER(WHERE ok) passed,count(*) total,
 jsonb_agg(jsonb_build_object('case',name,'detail',detail)) FILTER (WHERE NOT ok) failures FROM t_results;
ROLLBACK;
