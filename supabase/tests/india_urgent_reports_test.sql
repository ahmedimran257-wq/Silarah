-- Staging or a fresh local test DB. Synthetic members, no image or outgoing mail.
-- The transaction must end in ROLLBACK even when all assertions pass.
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
    'vcqa.' || right(p_id::text, 12) || '@gmail.com', now(), now(), now(), '{}', '{}');
  INSERT INTO public.users(id, email, gender, country_code, timezone, subscription_status)
  VALUES (p_id, 'vcqa.' || right(p_id::text, 12) || '@gmail.com', p_gender, 'IN', 'Asia/Kolkata', 'none');
  INSERT INTO public.profiles(user_id, first_name, last_name, date_of_birth, gender,
    country_code, visibility, onboarding_completed, city_id)
  VALUES (p_id, p_first, 'Qatest', date '1995-01-01', p_gender, 'IN', 'visible', true,
    (SELECT c.id FROM public.cities c JOIN public.regions r ON r.id = c.region_id
     WHERE upper(r.country_code) = 'IN' ORDER BY c.id LIMIT 1));
END $$;


-- Match the service identity used by the signing worker. Return only
-- eligibility, never a path, member identity, image or signed URL.
CREATE FUNCTION pg_temp.can_sign(viewer uuid, owner_id uuid) RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE allowed boolean;
BEGIN
  PERFORM set_config('request.jwt.claims','{"role":"service_role"}',true);
  PERFORM set_config('role','service_role',true);
  SELECT EXISTS(SELECT FROM public.get_authorized_photo_paths(viewer,ARRAY[owner_id],0)) INTO allowed;
  PERFORM set_config('role','postgres',true);
  RETURN allowed;
END $$;

DO $test$
DECLARE
  staff uuid := gen_random_uuid();
  support_user uuid := gen_random_uuid();
  reporter uuid := gen_random_uuid();
  subject uuid := gen_random_uuid();
  other_member uuid := gen_random_uuid();
  stranger uuid := gen_random_uuid();
  photo uuid;
  thread uuid;
  msg uuid;
  alt_msg uuid;
  legacy_msg uuid;
  case_id uuid;
  result jsonb;
  original uuid;
  n bigint;
  c integer;
  label text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='private'
    AND table_name='staff_alert_emails' AND column_name='sandboxed_at' AND column_default IS NOT NULL) THEN
    RAISE EXCEPTION 'Requires staging mail sandbox';
  END IF;
  PERFORM pg_temp.staff(staff,'moderator');
  PERFORM pg_temp.staff(support_user,'support');
  PERFORM pg_temp.member(reporter,'female','Firstqa');
  PERFORM pg_temp.member(subject,'male','Secondqa');
  PERFORM pg_temp.member(other_member,'male','Thirdqa');
  PERFORM pg_temp.member(stranger,'female','Fourthqa');
  INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
    SELECT id, user_id || '/fixture.jpg',0,'active',true,true,'approved'
    FROM public.profiles WHERE user_id=subject RETURNING id INTO photo;
  UPDATE public.profiles SET visibility='visible', photo_privacy='public', approved_at=now() WHERE user_id IN (subject,stranger);
  INSERT INTO public.matches(user_a,user_b,status,guardian_approved) VALUES(subject,stranger,'active',true);
  PERFORM pg_temp.ok('authorized matched member can sign public photo before hold',pg_temp.can_sign(stranger,subject));
  PERFORM pg_temp.ok('signed-out roles cannot read private evidence or sign photos',
    NOT has_function_privilege('anon','public.get_authorized_photo_paths(uuid,uuid[],integer)','EXECUTE')
    AND NOT has_function_privilege('anon','public.admin_message_reports_with_holds(integer)','EXECUTE')
    AND NOT has_table_privilege('anon','private.message_safety_holds','SELECT'));

  result := pg_temp.as_user(stranger,format('SELECT to_jsonb(photo_count) FROM public.get_photo_access_context(%L)',subject));
  PERFORM pg_temp.ok('published photo counted by a second member',result='1'::jsonb,result->>'message');
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.submit_user_report(%L,%L,NULL))',reporter,'intimate_image'));
  PERFORM pg_temp.ok('self report refused', result->>'message'='cannot_report_self',result->>'message');
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.submit_user_report(%L,%L,NULL))',other_member,'harassing_calls'));
  PERFORM pg_temp.ok('call harassment accepted and routed', EXISTS(
    SELECT FROM public.reports WHERE reporter_id=reporter AND reported_user_id=other_member AND reason='harassing_calls' AND due_at IS NULL
  ) AND EXISTS(SELECT FROM public.admin_notifications WHERE related_user_id=other_member AND type='harassing_calls_report'),result->>'message');
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.submit_user_report(%L,%L,NULL))',subject,'other'));
  SELECT id INTO original FROM public.reports WHERE reporter_id=reporter AND reported_user_id=subject;
  SELECT count(*) INTO n FROM private.staff_alert_emails WHERE alert_key='urgent_profile_report';
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.submit_user_report(%L,%L,%L))',subject,'intimate_image','fixture-location'));
  PERFORM pg_temp.ok('ordinary report escalated with same reference',result=to_jsonb(original),result->>'message');
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.submit_user_report(%L,%L,NULL))',subject,'other'));
  PERFORM pg_temp.ok('duplicate cannot downgrade, lose details or reset deadline',EXISTS(
    SELECT FROM public.reports WHERE id=original AND reason='intimate_image' AND description='fixture-location'
      AND due_at=now()+interval '2 hours' AND urgent_stage=0));
  UPDATE public.reports SET created_at=now()+interval '1 hour',due_at=now()+interval '2 days' WHERE id=original;
  PERFORM pg_temp.ok('original receipt and deadline are immutable on update',EXISTS(
    SELECT FROM public.reports WHERE id=original AND created_at=now() AND due_at=now()+interval '2 hours'));
  PERFORM pg_temp.ok('one private inbox alert on first escalation',1=(SELECT count(*) FROM public.admin_notifications
    WHERE type='urgent_profile_report' AND related_user_id=subject AND message NOT LIKE '%fixture-location%'));
  PERFORM pg_temp.ok('one sandboxed email, no report contents',n+1=(SELECT count(*) FROM private.staff_alert_emails
    WHERE alert_key='urgent_profile_report') AND EXISTS (SELECT FROM private.staff_alert_emails WHERE alert_key='urgent_profile_report'
    AND sandboxed_at IS NOT NULL AND message NOT LIKE '%fixture-location%' AND created_at>=now()));
  PERFORM pg_temp.ok('report alone does not hide or delete photo',EXISTS(SELECT FROM public.photos WHERE id=photo AND status='active'));
  result := pg_temp.as_user(staff,'SELECT public.admin_reports_by_reason(NULL,1)',true);
  PERFORM pg_temp.ok('profiles sorted by deadline before limit',result#>>'{rows,0,due_at}' IS NOT NULL,result->>'message');
  result := pg_temp.as_user(staff,$q$SELECT public.admin_reports_by_reason('intimate_image',100)$q$,true);
  PERFORM pg_temp.ok('typed queue exposes due time',EXISTS (SELECT FROM jsonb_array_elements(result->'rows') t
    WHERE t->>'report_id'=original::text AND (t->>'due_at')::timestamptz=now()+interval '2 hours'),result->>'message');
  result := pg_temp.as_user(reporter,'SELECT public.admin_reports_by_reason(NULL,1)');
  PERFORM pg_temp.ok('member denied staff reports',result?'error');
  result := pg_temp.as_user(support_user,format('SELECT to_jsonb(public.admin_set_photo_safety_hold(%L,true,%L))',photo,'fixture report'),true);
  PERFORM pg_temp.ok('support cannot hide photos', result->>'error'='42501');
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_set_photo_safety_hold(%L,true,%L))',photo,'fixture report'));
  PERFORM pg_temp.ok('moderator without MFA cannot restrict photos', result->>'error'='42501');
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_set_photo_safety_hold(%L,true,%L))',photo,'fixture report'),true);
  PERFORM pg_temp.ok('moderator can restrict a single published photo',EXISTS(
    SELECT FROM public.photos WHERE id=photo AND NOT admin_approved AND status='safety_hold'),result->>'message');
  result := pg_temp.as_user(stranger,format('SELECT to_jsonb(photo_count) FROM public.get_photo_access_context(%L)',subject));
  PERFORM pg_temp.ok('second account cannot get held photo',coalesce(result='0'::jsonb,result IS NULL),result->>'message');
  PERFORM pg_temp.ok('hold denies fresh signed paths including existing matches and owner',
    NOT pg_temp.can_sign(stranger,subject) AND NOT pg_temp.can_sign(subject,subject));
  PERFORM pg_temp.ok('no photo deletion job created',NOT EXISTS(SELECT FROM private.storage_deletion_jobs WHERE photo_id=photo));
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_set_photo_safety_hold(%L,false,%L))',photo,'cleared fixture'),true);
  PERFORM pg_temp.ok('release after review',EXISTS(SELECT FROM public.photos WHERE id=photo AND admin_approved AND status='active'),result->>'message');
  result := pg_temp.as_user(stranger,format('SELECT to_jsonb(photo_count) FROM public.get_photo_access_context(%L)',subject));
  PERFORM pg_temp.ok('other account sees released photo again', result='1'::jsonb,result->>'message');
  PERFORM pg_temp.ok('signing resumes only after release',pg_temp.can_sign(stranger,subject));
  PERFORM pg_temp.ok('both photo decisions audited',2=(SELECT count(*) FROM public.admin_audit_log WHERE target_user_id=subject
    AND action_type IN ('photo_safety_hold','photo_safety_release')));
  result := pg_temp.as_user(stranger,format('SELECT to_jsonb(public.submit_user_report(%L,%L,NULL))',other_member,'impersonation'));
  PERFORM pg_temp.ok('impersonation recognized',EXISTS (SELECT FROM public.reports WHERE reporter_id=stranger
    AND reason='impersonation' AND due_at=created_at+interval '2 hours'),result->>'message');

  INSERT INTO public.matches(user_a,user_b,status,guardian_approved) VALUES (subject,reporter,'active',true) RETURNING id INTO thread;
  UPDATE public.users SET subscription_status='active', subscription_expires_at=now()+interval '1 day' WHERE id=subject;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',subject,'role','authenticated')::text,true);
  INSERT INTO public.messages(match_id,sender_id,receiver_id,content,translations)
    VALUES (thread,subject,reporter,'ordinary fixture','{"hi":"fixture text"}') RETURNING id INTO msg;
  INSERT INTO public.messages(match_id,sender_id,receiver_id,content)
    VALUES (thread,subject,reporter,'another fixture') RETURNING id INTO alt_msg;
  INSERT INTO public.messages(match_id,sender_id,receiver_id,content)
    VALUES (thread,subject,reporter,'legacy fixture') RETURNING id INTO legacy_msg;
  result := pg_temp.as_user(stranger,format('SELECT to_jsonb(public.report_chat_message(%L,%L,NULL))',msg,'intimate_image'));
  PERFORM pg_temp.ok('nonrecipient refused',result->>'message'='message_not_reportable',result->>'message');
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.report_chat_message(%L,%L,NULL))',msg,'impersonation'));
  SELECT id INTO case_id FROM public.message_reports WHERE message_id=msg;
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.submit_message_report(%L,%L,NULL))',msg,'impersonation'));
  PERFORM pg_temp.ok('new chat RPC confirms the original reference',result=to_jsonb(case_id),result->>'message');
  PERFORM pg_temp.ok('chat complaint with correct two hour time',EXISTS(
    SELECT FROM public.message_reports WHERE id=case_id AND reason='impersonation' AND due_at=created_at+interval '2 hours'),result->>'message');
  PERFORM pg_temp.ok('reported match closes',EXISTS(SELECT FROM public.matches WHERE id=thread AND status='reported'));
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.report_chat_message(%L,%L,NULL))',msg,'other'));
  PERFORM pg_temp.ok('chat duplicate remains urgent with one alert',EXISTS(SELECT FROM public.message_reports WHERE id=case_id AND reason='impersonation')
    AND 1=(SELECT count(*) FROM public.admin_notifications WHERE type='urgent_message_report' AND related_user_id=subject));
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.report_chat_message(%L,%L,NULL))',legacy_msg,'inappropriate'));
  PERFORM pg_temp.ok('older chat category still gets an urgent deadline',EXISTS(
    SELECT FROM public.message_reports WHERE message_id=legacy_msg AND due_at=created_at+interval '2 hours'),result->>'message');
  result := pg_temp.as_user(staff,'SELECT public.admin_message_reports_with_holds(1)',true);
  PERFORM pg_temp.ok('chat deadlines prioritized before limit',result#>>'{0,due_at}' IS NOT NULL,result->>'message');
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.admin_hold_reported_message(%L))',case_id));
  PERFORM pg_temp.ok('member cannot hide a message for everyone',result->>'error'='42501');
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_hold_reported_message(%L))',case_id),true);
  PERFORM pg_temp.ok('hold stops message and translation reads',EXISTS(SELECT FROM public.messages WHERE id=msg
    AND content='[Removed by Silarah]' AND translations='{}'::jsonb),result->>'message');
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_hold_reported_message(%L))',case_id),true);
  PERFORM pg_temp.ok('repeating a hold never replaces evidence with a placeholder',1=(
    SELECT count(*) FROM private.message_safety_holds WHERE message_id=msg AND original_content='ordinary fixture'));
  UPDATE public.messages SET translations='{"hi":"retry"}' WHERE id=msg;
  PERFORM pg_temp.ok('no extra worker privilege for members',
    NOT has_function_privilege('authenticated','private.set_message_hold(uuid,boolean)','EXECUTE')
    AND NOT has_function_privilege('authenticated','private.capture_urgent_report_alerts()','EXECUTE'));
  PERFORM pg_temp.ok('late translation cannot re-expose text',EXISTS(SELECT FROM public.messages WHERE id=msg AND translations='{}'::jsonb));
  result := pg_temp.as_user(staff,'SELECT public.admin_message_reports_with_holds(100)',true);
  PERFORM pg_temp.ok('only staff review can see original and deadline',EXISTS(SELECT FROM jsonb_array_elements(
    CASE WHEN jsonb_typeof(result)='array' THEN result ELSE '[]'::jsonb END) t WHERE t->>'report_id'=case_id::text
    AND t->>'on_hold'='true' AND t->>'message_content'='ordinary fixture' AND t->>'due_at' IS NOT NULL),result->>'message');
  result := pg_temp.as_user(reporter,'SELECT public.admin_message_reports_with_holds(1)');
  PERFORM pg_temp.ok('reporter cannot view staff evidence',result->>'error'='42501'
    AND NOT has_table_privilege('authenticated','private.message_safety_holds','SELECT'));
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_resolve_message_report(%L,%L))',case_id,'dismissed'),true);
  PERFORM pg_temp.ok('dismissal restores original and removes private duplicate', EXISTS(
    SELECT FROM public.messages WHERE id=msg AND content='ordinary fixture' AND translations->>'hi'='fixture text')
    AND NOT EXISTS (SELECT FROM private.message_safety_holds WHERE message_id=msg), result->>'message');
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.report_chat_message(%L,%L,NULL))',alt_msg,'intimate_image'));
  result := pg_temp.as_user(reporter,format('SELECT to_jsonb(public.submit_message_report(%L,%L,NULL))',msg,'impersonation'));
  PERFORM pg_temp.ok('a closed report never gives a false new receipt',result IS NULL);
  SELECT id INTO case_id FROM public.message_reports WHERE message_id=alt_msg;
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_resolve_message_report(%L,%L))',case_id,'actioned'),true);
  PERFORM pg_temp.ok('action without interim hold still removes access and restricts sender',EXISTS(
    SELECT FROM public.messages WHERE id=alt_msg AND content='[Removed by Silarah]')
    AND EXISTS (SELECT FROM public.users WHERE id=subject AND messaging_suspended_until>now()),result->>'message');

  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_set_photo_safety_hold(%L,true,%L))',photo,'another review'),true);
  INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
    SELECT id, user_id || '/replacement.jpg',0,'active',true,true,'approved' FROM public.profiles WHERE user_id=subject;
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_set_photo_safety_hold(%L,false,%L))',photo,'release check'),true);
  PERFORM pg_temp.ok('release cannot overwrite a new photo',result->>'message'='photo_replaced_or_removed');
  result := pg_temp.as_user(staff,format('SELECT public.admin_remove_member_photo(%L,%L)',photo,'reviewed fixture'),true);
  PERFORM pg_temp.ok('authorized final removal without republishing',EXISTS(
    SELECT FROM public.photos WHERE id=photo AND status='deletion_pending'),result->>'message');

  UPDATE public.profiles SET visibility='paused' WHERE user_id=subject;
  SELECT id INTO photo FROM public.photos WHERE storage_path=subject||'/replacement.jpg';
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_set_photo_safety_hold(%L,true,%L))',photo,'paused member'),true);
  PERFORM pg_temp.ok('paused member photo can be held',EXISTS(SELECT FROM public.photos WHERE id=photo AND status='safety_hold'),result->>'message');
  result := pg_temp.as_user(staff,format('SELECT to_jsonb(public.admin_set_photo_safety_hold(%L,false,%L))',photo,'verified appeal'),true);
  PERFORM pg_temp.ok('release never resumes a manually paused member',EXISTS(
    SELECT FROM public.profiles p JOIN public.photos ph ON ph.profile_id=p.id
    WHERE ph.id=photo AND p.visibility='paused' AND ph.status='active'),result->>'message');

  -- Simulate elapsed times with backdated synthetic complaints, never change the server clock.
  FOR c IN 1..4 LOOP
    label := (ARRAY['fake_profile','inappropriate_photos','underage','fake_profile'])[c];
    INSERT INTO public.reports(reporter_id,reported_user_id,reason,status,created_at) VALUES
      ((ARRAY[subject,subject,other_member,other_member])[c],(ARRAY[stranger,reporter,stranger,reporter])[c],
       label,'pending',now()-make_interval(secs=>(ARRAY[1799,1800,3600,7200])[c]));
  END LOOP;
  PERFORM private.capture_urgent_report_alerts();
  PERFORM pg_temp.ok('legacy, underage and exact escalation cutoffs',4=(SELECT count(*) FROM public.reports
    WHERE reporter_id IN (subject,other_member) AND due_at=created_at+interval '2 hours'
      AND urgent_stage=CASE extract(epoch FROM now()-created_at) WHEN 1799 THEN 0 WHEN 1800 THEN 1 WHEN 3600 THEN 2 WHEN 7200 THEN 3 END));
  SELECT count(*) INTO n FROM private.staff_alert_emails WHERE alert_key LIKE 'urgent_%';
  PERFORM private.capture_urgent_report_alerts();
  PERFORM pg_temp.ok('second sweep does not repeat pages',n=(SELECT count(*) FROM private.staff_alert_emails WHERE alert_key LIKE 'urgent_%'));
  PERFORM pg_temp.ok('worker attached to monitored periodic job',
    strpos(pg_get_functiondef('private.capture_staff_deadline_alerts()'::regprocedure),'PERFORM private.capture_urgent_report_alerts()')>0
    AND EXISTS (SELECT FROM cron.job WHERE active AND command LIKE '%capture_staff_deadline_alerts%'));
  PERFORM pg_temp.ok('both current and prior client policy versions accepted by consent hooks',6=(
    SELECT count(*) FROM pg_proc WHERE proname IN ('sync_my_user','download_my_data','get_my_policy_reminder_state',
      'acknowledge_policy_reminder','begin_signup_consent_transaction','finalize_signup_consents')
      AND prosrc LIKE '%2.8.2%' AND (proname IN ('download_my_data','get_my_policy_reminder_state') OR prosrc LIKE '%2.8.1%')));
END;
$test$;
-- Emit TAP for supabase test db and keep the aggregate for staging CLI checks.
SELECT '1..' || count(*) FROM t_results;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM t_results ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed,count(*) AS total,
  jsonb_agg(jsonb_build_object('case',name,'detail',detail)) FILTER (WHERE NOT ok) AS failures
FROM t_results;
ROLLBACK;
