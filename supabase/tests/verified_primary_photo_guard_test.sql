-- Run transactionally on staging. Only synthetic identities and image paths.
BEGIN;
CREATE FUNCTION pg_temp.test_primary_photo_guard() RETURNS SETOF text LANGUAGE plpgsql AS $tests$
DECLARE
  boss uuid := gen_random_uuid();
  u uuid := gen_random_uuid();
  pid uuid;
  main uuid;
  pending uuid;
  old_upload uuid;
  approval record;
  scenario text;
  test_number integer := 4;
BEGIN
  RETURN NEXT '1..9';
  INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at,raw_app_meta_data,raw_user_meta_data)
    VALUES (boss,'authenticated','authenticated',boss||'@qa.silarah.com',now(),now(),now(),'{}','{}'),
           (u,'authenticated','authenticated',u||'@qa.silarah.com',now(),now(),now(),'{}','{}');
  INSERT INTO auth.sessions(id,user_id,created_at,updated_at,aal) VALUES (boss,boss,now(),now(),'aal2');
  INSERT INTO public.admin_memberships(user_id,role,status) VALUES (boss,'super_admin','active');
  INSERT INTO public.users(id,email,gender,country_code,timezone,created_at,onboarding_step)
    VALUES (u,u||'@qa.silarah.com','male','IN','Asia/Kolkata',now(),2);


  INSERT INTO public.profiles(user_id,first_name,last_name,date_of_birth,gender,country_code,visibility,onboarding_completed,city_id)
    VALUES (u,'Badge','Fixture',date '1994-01-01','male','IN','visible',true,
      (SELECT c.id FROM public.cities c JOIN public.regions region ON region.id=c.region_id WHERE region.country_code='IN' LIMIT 1))
    RETURNING id INTO pid;
  INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
    VALUES (pid,u||'/primary.jpg',0,'active',true,true,'approved') RETURNING id INTO main;
  INSERT INTO public.photo_verification_submissions(user_id,profile_id,primary_photo_id,status,submitted_at)
    VALUES(u,pid,main,'pending',now()) RETURNING id INTO pending;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  IF (SELECT photo_verified FROM public.get_member_trust_summaries(ARRAY[u])) IS DISTINCT FROM false
     THEN RAISE EXCEPTION 'Badge issued before approval'; END IF;
  RETURN NEXT 'ok 1 - pending photos have no verification badge';
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',boss,'role','authenticated','aal','aal2','session_id',boss)::text,true);
  PERFORM public.admin_review_photo_verification(pending,'approve',NULL,true,true,true);
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  SELECT * INTO STRICT approval FROM public.get_my_photo_verification_status();
  IF approval.status <> 'approved' OR approval.paused_at IS NOT NULL
     OR (SELECT photo_verified FROM public.get_member_trust_summaries(ARRAY[u])) IS DISTINCT FROM true
     THEN RAISE EXCEPTION 'Badge did not appear after approval'; END IF;
  RETURN NEXT 'ok 2 - staff approval activates the photo badge';
  UPDATE public.photos SET storage_path=storage_path,order_index=0,admin_approved=true,nsfw_cleared=true,status='active' WHERE id=main;
  IF NOT (SELECT is_verified AND has_verification_badge FROM public.profiles WHERE id=pid)
     THEN RAISE EXCEPTION 'Same-value save paused the badge'; END IF;
  RETURN NEXT 'ok 3 - saving an unchanged main photo keeps the badge';
  INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
    VALUES (pid,u||'/other.jpg',1,'active',true,true,'approved');
  UPDATE public.photos SET storage_path=u||'/different.jpg' WHERE profile_id=pid AND order_index=1;
  DELETE FROM public.photos WHERE profile_id=pid AND order_index=1;
  INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
    VALUES (pid,u||'/old.jpg',0,'rejected',false,false,'rejected') RETURNING id INTO old_upload;
  DELETE FROM public.photos WHERE id=old_upload;
  IF (SELECT photo_verified FROM public.get_member_trust_summaries(ARRAY[u])) IS DISTINCT FROM true
     THEN RAISE EXCEPTION 'Secondary edit or retired upload paused the badge'; END IF;
  RETURN NEXT 'ok 4 - secondary edits and retired uploads leave verification alone';
  FOREACH scenario IN ARRAY ARRAY['demote','path','safety','moderation','remove'] LOOP
    BEGIN
      CASE scenario
        WHEN 'demote' THEN UPDATE public.photos SET order_index=1 WHERE id=main;
        WHEN 'path' THEN UPDATE public.photos SET storage_path=u||'/changed.jpg' WHERE id=main;
        WHEN 'safety' THEN UPDATE public.photos SET nsfw_cleared=false WHERE id=main;
        WHEN 'moderation' THEN UPDATE public.photos SET admin_approved=false WHERE id=main;
        WHEN 'remove' THEN UPDATE public.photos SET status='deletion_pending' WHERE id=main;
      END CASE;
      IF NOT EXISTS(SELECT FROM public.profiles WHERE id=pid AND NOT has_verification_badge AND NOT is_verified
        AND photo_verification_paused_at IS NOT NULL AND photo_verification_pause_reason='primary_photo_changed')
        OR (SELECT photo_verified FROM public.get_member_trust_summaries(ARRAY[u])) IS DISTINCT FROM false
        THEN RAISE EXCEPTION 'Unsafe badge retained in %',scenario; END IF;
      UPDATE public.photos SET order_index=0,storage_path=u||'/primary.jpg',nsfw_cleared=true,admin_approved=true,status='active' WHERE id=main;
      IF (SELECT photo_verified FROM public.get_member_trust_summaries(ARRAY[u])) IS DISTINCT FROM false
        THEN RAISE EXCEPTION 'Automatic reapproval in %',scenario; END IF;
      RAISE SQLSTATE 'ZQ001'; -- restore the same approved baseline between cases
    EXCEPTION WHEN SQLSTATE 'ZQ001' THEN NULL;
    END;
    test_number := test_number + 1;
    RETURN NEXT format('ok %s - %s pauses the badge until a new review', test_number, scenario);
  END LOOP;
END;
$tests$;
SELECT * FROM pg_temp.test_primary_photo_guard();
ROLLBACK;
