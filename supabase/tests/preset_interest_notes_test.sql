-- Synthetic members only. Exercise the same authenticated RPC as the phone.
BEGIN;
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
 sender uuid := gen_random_uuid();
 outsider uuid := gen_random_uuid();
 receiver uuid;
 note_id uuid;
 opt text;
 n int;
 result jsonb;
 choices text[] := ARRAY['Assalamu alaikum. I liked your profile.','It seems we share similar values.','Would you like to talk about our plans for the future?','Could our families speak when you feel ready?'];
BEGIN
 PERFORM pg_temp.member(sender,'female','Aisha');
 PERFORM pg_temp.member(outsider,'female','Sara');
 receiver:= gen_random_uuid();
 PERFORM pg_temp.member(receiver,'male','Yusuf');
 PERFORM pg_temp.ok('private guard is not callable by members',
   NOT has_function_privilege('authenticated','private.is_interest_note(text)','EXECUTE'));
 FOREACH opt IN ARRAY ARRAY['Any typed greeting','90🌿00🌿00🌿00🌿00','۹۰ ۰۰ ۰۰ ۰۰ ۰۰','wa.me/example',
   'somebody@example.invalid', 'ninezerozerozerozerozerozerozerozerozero', '9OOOOOOOOO','@username',
   'سلام','हैलो','বাংলা','مرحبا','selam','bonjour','hello','hallo','hai','salam',choices[1]||chr(8203),choices[2]||'!'] LOOP
    result:=pg_temp.as_user(sender,format('SELECT to_jsonb(public.send_interest(%L,%L))',receiver,opt));
    PERFORM pg_temp.ok('reject non-template before insert',result->>'message'='interest_note_blocked',result->>'message');
 END LOOP;
 PERFORM pg_temp.ok('no rejected interest can use an allowance or be read',NOT EXISTS(SELECT FROM public.interests WHERE sender_id=sender));
 FOR n IN 1..5 LOOP
    IF n > 1 THEN
      receiver:=gen_random_uuid();
      PERFORM pg_temp.member(receiver,'male','Yusuf');
    END IF;
    opt:=choices[n];
    result:=pg_temp.as_user(sender,format('SELECT to_jsonb(public.send_interest(%L,%L))',receiver,opt));
    IF jsonb_typeof(result)='string' THEN
      note_id:=(result#>>'{}')::uuid;
      PERFORM pg_temp.ok('stored canonical or null '||n,
        EXISTS(SELECT FROM public.interests i WHERE id=note_id AND i.note IS NOT DISTINCT FROM opt AND status='pending'));
      result:=pg_temp.as_user(receiver,format('SELECT jsonb_build_object(''ok'',note IS NOT DISTINCT FROM %L) FROM public.interests WHERE id=%L',opt,note_id));
      PERFORM pg_temp.ok('recipient sees the same choice '||n,(result->>'ok')::boolean,result->>'message');
      BEGIN
        UPDATE public.interests SET note='unapproved text' WHERE id=note_id;
        PERFORM pg_temp.ok('write guard',false);
      EXCEPTION WHEN OTHERS THEN
        PERFORM pg_temp.ok('write guard',SQLERRM='interest_note_blocked',SQLERRM);
      END;
    ELSE
      PERFORM pg_temp.ok('canonical RPC '||n,false,result->>'message');
    END IF;
 END LOOP;
 PERFORM pg_temp.ok('exactly five valid sends',(SELECT count(*)=5 FROM public.interests WHERE sender_id=sender));
 result:=pg_temp.as_user(sender,format('SELECT jsonb_build_object(''n'',count(*)) FROM
   (SELECT id,receiver_id,note,status,created_at,expires_at FROM public.interests WHERE sender_id=%L) x',sender));
 PERFORM pg_temp.ok('sender can read the five sent interests',result->>'n'='5',result->>'message');
 result:=pg_temp.as_user(outsider,format('SELECT jsonb_build_object(''n'',count(*)) FROM public.interests WHERE sender_id=%L',sender));
 PERFORM pg_temp.ok('another member cannot read the interests',result->>'n'='0',result->>'message');
 PERFORM pg_temp.ok('member writes still require RPCs',
   NOT has_table_privilege('authenticated','public.interests','INSERT,UPDATE,DELETE'));
END $test$;
-- Emit TAP for supabase test db and keep the aggregate for staging CLI checks.
SELECT '1..' || count(*) FROM t_results;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM t_results ORDER BY n;
SELECT '# ' || n || ' - ' || name || ': ' || coalesce(detail, 'unexpected result') FROM t_results WHERE NOT ok;
SELECT count(*) FILTER(WHERE ok) passed,count(*) total,
 jsonb_agg(jsonb_build_object('case',name,'detail',detail)) FILTER (WHERE NOT ok) failures FROM t_results;
ROLLBACK;
