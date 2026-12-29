-- Staging only. Exercise the actual directory, MFA gate and snapshot clock.
BEGIN;
SET LOCAL timezone = 'UTC';
CREATE FUNCTION pg_temp.test_signup_directory() RETURNS SETOF text LANGUAGE plpgsql AS $test$
DECLARE
  boss uuid := gen_random_uuid();
  u uuid := gen_random_uuid();
  pid uuid;
  r record;
  start_ist timestamptz := date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata';
  before_count bigint;
BEGIN
  RETURN NEXT '1..10';
  IF has_function_privilege('anon','public.admin_user_directory_keyset_v2(text,integer,timestamptz,uuid)','EXECUTE')
    THEN RAISE EXCEPTION 'Anonymous directory access'; END IF;
  RETURN NEXT 'ok 1 - anonymous directory access is denied';

  INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at,raw_app_meta_data,raw_user_meta_data)
    VALUES (boss,'authenticated','authenticated',boss||'@qa.silarah.com',now(),now(),now(),'{}','{}'),
           (u,'authenticated','authenticated',u||'@qa.silarah.com',now(),now(),now(),'{}','{}');
  INSERT INTO auth.sessions(id,user_id,created_at,updated_at,aal) VALUES (boss,boss,now(),now(),'aal2');
  INSERT INTO public.admin_memberships(user_id,role,status) VALUES (boss,'super_admin','active');
  SELECT count(*) INTO before_count FROM public.users WHERE created_at >= start_ist;
  INSERT INTO public.users(id,email,gender,country_code,timezone,created_at,onboarding_step)
    VALUES (u,u||'@qa.silarah.com','male','IN','Asia/Kolkata',start_ist,2);

  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',boss,'role','authenticated','aal','aal1','session_id',boss)::text,true);
  BEGIN
    PERFORM public.admin_user_directory_keyset_v2(u::text);
    RAISE EXCEPTION 'MFA missing';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RETURN NEXT 'ok 2 - staff need a second factor';
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',boss,'role','authenticated','aal','aal2','session_id',boss)::text,true);
  SELECT * INTO STRICT r FROM public.admin_user_directory_keyset_v2(u::text);
  IF r.member_state IS DISTINCT FROM 'signup_started' OR r.profile_id IS NOT NULL OR r.can_approve_profile
     OR r.onboarding_step <> 2 OR r.email = u||'@qa.silarah.com' THEN RAISE EXCEPTION 'Pre-profile account or masking'; END IF;
  IF EXISTS (SELECT FROM public.admin_user_directory_keyset_v2(u::text, 1, r.joined_at, u))
     THEN RAISE EXCEPTION 'Duplicate cursor row'; END IF;
  RETURN NEXT 'ok 3 - signup without a profile is masked and paginated correctly';
  PERFORM private.refresh_admin_metric_snapshots();
  IF (SELECT (payload->>'signupsToday')::bigint FROM private.admin_metric_snapshots WHERE metric_name='dashboard')
     IS DISTINCT FROM before_count+1 OR current_setting('timezone') <> 'UTC' THEN RAISE EXCEPTION 'IST midnight or clock leaked'; END IF;
  UPDATE public.users SET created_at = start_ist - interval '1 second' WHERE id=u;
  PERFORM private.refresh_admin_metric_snapshots();
  IF (SELECT (payload#>>'{traffic,signupsToday}')::bigint FROM private.admin_metric_snapshots WHERE metric_name='live_operations')
     IS DISTINCT FROM before_count THEN RAISE EXCEPTION 'Day before IST midnight'; END IF;
  RETURN NEXT 'ok 4 - both dashboards respect midnight in India and restore the caller clock';

  INSERT INTO public.profiles(user_id,first_name,last_name,date_of_birth,gender,country_code,visibility,onboarding_completed,city_id)
    VALUES (u,'Directory','Fixture',date '1994-01-01','male','IN','paused',false,
      (SELECT c.id FROM public.cities c JOIN public.regions region ON region.id=c.region_id WHERE region.country_code='IN' LIMIT 1))
    RETURNING id INTO pid;
  SELECT * INTO STRICT r FROM public.admin_user_directory_keyset_v2(u::text);
  IF r.member_state IS DISTINCT FROM 'incomplete' OR r.can_approve_profile THEN RAISE EXCEPTION 'Unfinished miscounted as paused'; END IF;
  RETURN NEXT 'ok 5 - unfinished profiles are counted separately';
  UPDATE public.profiles SET onboarding_completed=true WHERE id=pid;
  SELECT * INTO STRICT r FROM public.admin_user_directory_keyset_v2(u::text);
  IF r.member_state IS DISTINCT FROM 'paused' OR r.can_approve_profile THEN RAISE EXCEPTION 'Pause not protected'; END IF;
  RETURN NEXT 'ok 6 - a completed paused profile stays protected';
  UPDATE public.profiles SET visibility='visible' WHERE id=pid;
  SELECT * INTO STRICT r FROM public.admin_user_directory_keyset_v2(u::text);
  IF r.member_state IS DISTINCT FROM 'photo_required' OR r.can_approve_profile THEN RAISE EXCEPTION 'Missing primary photo'; END IF;
  RETURN NEXT 'ok 7 - missing primary photo blocks approval';
  INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
    VALUES (pid,u||'/main.jpg',0,'active',true,true,'approved');
  SELECT * INTO STRICT r FROM public.admin_user_directory_keyset_v2(u::text);
  IF r.member_state IS DISTINCT FROM 'visible' THEN RAISE EXCEPTION 'Visible profile'; END IF;
  RETURN NEXT 'ok 8 - an eligible profile is visible';
  UPDATE public.profiles SET visibility='paused' WHERE id=pid;
  UPDATE public.users SET deletion_status='pending_deletion', deleted_at=now() WHERE id=u;
  SELECT * INTO STRICT r FROM public.admin_user_directory_keyset_v2(u::text);
  IF r.member_state IS DISTINCT FROM 'pending_deletion' OR r.can_approve_profile THEN RAISE EXCEPTION 'Deletion miscounted as pause'; END IF;
  RETURN NEXT 'ok 9 - pending deletion takes precedence over pause';
  IF NOT EXISTS (SELECT FROM public.admin_audit_log WHERE admin_id=boss AND action_type='admin_user_directory_read')
    THEN RAISE EXCEPTION 'Read audit missing'; END IF;
  RETURN NEXT 'ok 10 - directory reads are audited';
END;
$test$;
SELECT * FROM pg_temp.test_signup_directory();
ROLLBACK;
