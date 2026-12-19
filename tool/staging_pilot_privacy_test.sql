-- Staging only. Ephemeral members, staff and evidence. No external messages.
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
  a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid();
  staff_id uuid:=gen_random_uuid(); boss uuid:=gen_random_uuid();
  thread uuid:=gen_random_uuid(); msg uuid:=gen_random_uuid(); case_id uuid;
  ra jsonb; rb jsonb; res jsonb; query text;
BEGIN
  PERFORM pg_temp.member(a,'male','Example');
  PERFORM pg_temp.member(b,'female','Fixture');
  PERFORM pg_temp.staff(staff_id,'moderator');
  PERFORM pg_temp.staff(boss,'super_admin');
  INSERT INTO public.matches(id,user_a,user_b,status,guardian_approved) VALUES(thread,a,b,'active',true);
  -- Only the fixture needs access to create an ordinary chat message.
  INSERT INTO private.test_premium_grants(batch_id,user_id,expires_at)
    VALUES('device-test-pilot-'||a::text,a,now()+interval '1 hour');
  INSERT INTO public.messages(id,match_id,sender_id,receiver_id,content)
    VALUES (msg,thread,a,b,'current text');
  INSERT INTO private.pilot_edits(message_id,old_body,edited_at) VALUES
    (msg,'earlier version one',now()-interval '2 minutes'),
    (msg,'earlier version two',now()-interval '1 minute');
  INSERT INTO private.pilot_answers VALUES(thread,a,1,0,true),(thread,b,1,2,false);
  INSERT INTO private.pilot_intros(member,pair,lines) VALUES(a,thread,ARRAY[4,2,3,1]::smallint[]);
  INSERT INTO private.pilot_alerts(account,filters) VALUES(a,jsonb_build_object('state_name','Kerala'));
  INSERT INTO private.discovery_progress(viewer,profile,seen_at,dismissed)
    SELECT a,id,now()-interval '70 days',true FROM public.profiles WHERE user_id=b;
  PERFORM pg_temp.ok('no direct access to export supplement',
    pg_temp.as_user(a,'select private.member_pilot_archive()')->>'error'='42501');
  PERFORM pg_temp.ok('no member expiry job access',
    pg_temp.as_user(a,'select to_jsonb(private.expire_pilot_lines())')->>'error'='42501');
  ra:=pg_temp.as_user(a,'select public.download_my_data(null)');
  rb:=pg_temp.as_user(b,'select public.download_my_data(null)');
  PERFORM pg_temp.ok('normal exports succeed',ra ? 'policy_version' AND rb ? 'policy_version',ra->>'error');
  PERFORM pg_temp.ok('one own answer only',jsonb_array_length(ra->'before_nikah_answers')=1
    AND ra#>>'{before_nikah_answers,0,answer}'='0' AND rb#>>'{before_nikah_answers,0,answer}'='2');
  PERFORM pg_temp.ok('own alerts only',ra#>>'{saved_search_alerts,0,filters,state_name}'='Kerala'
    AND rb->'saved_search_alerts'='[]'::jsonb);
  PERFORM pg_temp.ok('odd intro turns only',jsonb_array_length(ra->'introduction_messages_sent')=2
    AND ra#>>'{introduction_messages_sent,0,preset}'='4' AND ra#>>'{introduction_messages_sent,1,preset}'='3');
  PERFORM pg_temp.ok('even intro turns only',jsonb_array_length(rb->'introduction_messages_sent')=2
    AND rb#>>'{introduction_messages_sent,0,preset}'='2' AND rb#>>'{introduction_messages_sent,1,preset}'='1');
  PERFORM pg_temp.ok('sender gets edit times only',jsonb_array_length(ra->'sent_message_edits')=2
    AND rb->'sent_message_edits'='[]'::jsonb AND (ra::text||rb::text) NOT LIKE '%earlier version%');
  PERFORM pg_temp.ok('private history excludes viewer identities',
    ra#>>'{discovery_history,0,hidden}'='true' AND rb->'discovery_history'='[]'::jsonb
    AND (ra->'discovery_history')::text NOT LIKE '%'||b||'%');
  PERFORM private.expire_pilot_lines();
  PERFORM pg_temp.ok('active turns preserved',(SELECT cardinality(lines)=4 FROM private.pilot_intros WHERE member=a));
  UPDATE private.pilot_intros SET until_at=now() WHERE member=a;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
  PERFORM pg_temp.ok('expired turns immediately absent',private.member_pilot_archive()->'introduction_messages_sent'='[]'::jsonb);
  PERFORM private.expire_pilot_lines();
  PERFORM pg_temp.ok('purge preserves consumed trial',(SELECT cardinality(lines)=0 FROM private.pilot_intros WHERE member=a));
  res:=pg_temp.as_user(b,format('SELECT to_jsonb(public.submit_message_report(%L,%L,NULL))',msg,'impersonation'));
  SELECT id INTO case_id FROM public.message_reports WHERE message_id=msg;
  PERFORM pg_temp.ok('report submitted',case_id IS NOT NULL,res->>'error');
  query:=format('SELECT public.admin_report_edit_history(%L)',case_id);
  PERFORM pg_temp.ok('normal member denied',pg_temp.as_user(b,query)->>'error'='42501');
  PERFORM pg_temp.ok('no MFA denied',pg_temp.as_user(staff_id,query)->>'error'='42501');
  PERFORM pg_temp.ok('anon cannot read',NOT has_function_privilege('anon','public.admin_report_edit_history(uuid)','execute'));
  res:=pg_temp.as_user(staff_id,'SELECT public.admin_message_reports_with_holds(100)',true);
  PERFORM pg_temp.ok('queue gives a count without prior content',EXISTS(
    SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(res)='array' THEN res ELSE '[]'::jsonb END) q
    WHERE q->>'report_id'=case_id::text AND q->>'edit_count'='2' AND q::text NOT LIKE '%earlier version%'));
  res:=pg_temp.as_user(staff_id,query,true);
  PERFORM pg_temp.ok('moderator retrieves chronological revisions',jsonb_array_length(
    CASE WHEN jsonb_typeof(res)='array' THEN res ELSE '[]'::jsonb END)=2
    AND res#>>'{0,text}'='earlier version one' AND res#>>'{1,text}'='earlier version two',res->>'error');
  PERFORM pg_temp.ok('super admin has same view',pg_temp.as_user(boss,query,true)=res);
  PERFORM pg_temp.ok('read audited without message body',EXISTS(SELECT FROM public.admin_audit_log
    WHERE admin_id=staff_id AND details->>'report_id'=case_id::text AND details->>'scope'='edit_history'
      AND details->>'versions'='2' AND details::text NOT LIKE '%earlier version%'));
  PERFORM pg_temp.ok('message id cannot substitute for report',pg_temp.as_user(staff_id,
    format('select public.admin_report_edit_history(%L)',msg),true)='[]'::jsonb);
  UPDATE public.message_reports SET status='dismissed' WHERE id=case_id;
  PERFORM pg_temp.ok('closed report denied',pg_temp.as_user(staff_id,query,true)='[]'::jsonb);
END $qa$;
SELECT count(*) FILTER (WHERE ok) passed,count(*) total,array_agg(name) FILTER(WHERE NOT ok) failures,
  array_agg(detail) FILTER(WHERE NOT ok) codes FROM t_results;
ROLLBACK;
