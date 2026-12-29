-- Staging and local CI only. No real identities, media or messages.
BEGIN;
CREATE FUNCTION pg_temp.check_fast_signup() RETURNS SETOF text LANGUAGE plpgsql AS $case$
DECLARE
  uid uuid;
  pid uuid;
  city integer;
  role_name text;
  is_guardian boolean;
  sex text;
  relation text;
  answer boolean;
  optional text;
  patch jsonb;
  saved public.profiles%ROWTYPE;
  n integer := 0;
BEGIN
  SELECT c.id INTO STRICT city FROM public.cities c
    JOIN public.regions r ON r.id=c.region_id
    WHERE r.country_code='IN' AND c.name='Mumbai' ORDER BY c.id LIMIT 1;
  RETURN NEXT '1..8';
  FOREACH role_name IN ARRAY ARRAY['self','guardian'] LOOP
    is_guardian := role_name='guardian';
    FOREACH sex IN ARRAY ARRAY['male','female'] LOOP
      FOREACH answer IN ARRAY ARRAY[true,false] LOOP
        uid := gen_random_uuid();
        relation := CASE WHEN NOT is_guardian THEN NULL WHEN sex='male' THEN 'son' ELSE 'daughter' END;
        INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at,raw_app_meta_data,raw_user_meta_data)
          VALUES(uid,'authenticated','authenticated',uid||'@qa.silarah.com',now(),now(),now(),'{}','{}');
        INSERT INTO public.users(id,email,gender,country_code,timezone)
          VALUES(uid,uid||'@qa.silarah.com',sex,'IN','Asia/Kolkata');
        PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',uid,'role','authenticated')::text,true);
        PERFORM public.save_onboarding_profile_type(CASE WHEN is_guardian THEN 'guardian' ELSE 'myself' END,coalesce(relation,'self'));
        PERFORM public.advance_onboarding_step_monotonic(1);
        PERFORM public.save_onboarding_location('IN',city,'Mumbai','Maharashtra',NULL,19.076,72.8777);
        PERFORM public.advance_onboarding_step_monotonic(2);
        PERFORM public.save_basic_identity_step(
          role_name,CASE WHEN is_guardian THEN 'parent' ELSE 'self' END,relation,'none',NULL,NULL,
          CASE WHEN is_guardian THEN 'guardian@example.invalid' ELSE NULL END,
          CASE WHEN is_guardian THEN 'full' ELSE NULL END,
          'Test','Fixture',date '1996-01-01',sex,170,NULL,'English',NULL,NULL,NULL,
          'IN','Mumbai','Maharashtra',NULL,19.076,72.8777);
        PERFORM public.advance_onboarding_step_monotonic(3);
        SELECT id INTO STRICT pid FROM public.profiles WHERE user_id=uid;
        IF NOT answer THEN
          PERFORM public.save_my_profile_bundle(jsonb_build_object('smoking_habit','never'));
        END IF;
        patch:=jsonb_build_object('deen_level','practicing','prays_five_daily',answer);
        optional := CASE WHEN is_guardian THEN NULL ELSE 'yes' END;
        IF NOT is_guardian THEN
          patch:=patch||jsonb_build_object('is_revert',optional,'sect','sunni','sub_sect','Hanafi')||
            CASE WHEN sex='male' THEN jsonb_build_object('beard','yes','religious_leadership','leads_prayer')
                 ELSE jsonb_build_object('hijab','always') END;
        END IF;
        PERFORM public.save_my_profile_bundle(patch,'{}');
        PERFORM public.advance_onboarding_step_monotonic(4);
        PERFORM public.patch_my_user(jsonb_build_object('is_guardian_path',is_guardian,'profile_owner_type',role_name));
        SELECT * INTO STRICT saved FROM public.profiles WHERE id=pid;
        IF saved.onboarding_step IS DISTINCT FROM 4 OR saved.prays_five_daily IS DISTINCT FROM answer
           OR saved.deen_level IS DISTINCT FROM 'practicing' OR saved.is_revert IS DISTINCT FROM optional
           OR saved.religious_leadership IS DISTINCT FROM (patch->>'religious_leadership')
           OR saved.diet_type IS NOT NULL OR saved.hookah_habit IS NOT NULL OR saved.vaping_habit IS NOT NULL
           OR saved.smoking_habit IS DISTINCT FROM (CASE WHEN answer THEN NULL ELSE 'never' END)
           OR (SELECT onboarding_step FROM public.users WHERE id=uid) IS DISTINCT FROM 4 THEN
          RAISE EXCEPTION 'Identity or resume mismatch for % % %', role_name,sex,answer;
        END IF;
        PERFORM public.set_my_photo_privacy('request_only');
        INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
          VALUES(pid,uid||'/fixture.jpg',0,'active',true,true,'approved');
        PERFORM public.advance_onboarding_step_monotonic(5);
        PERFORM public.complete_onboarding_profile();
        IF NOT EXISTS(SELECT FROM public.profiles p JOIN public.users u ON u.id=p.user_id
             WHERE p.id=pid AND p.onboarding_completed AND u.onboarding_completed
             AND p.onboarding_step=5 AND u.onboarding_step=5 AND p.visibility='visible') THEN
          RAISE EXCEPTION 'Completion failed for % % %',role_name,sex,answer;
        END IF;
        n:=n+1;
        RETURN NEXT format('ok %s - %s %s prayer=%s through completion',n,role_name,sex,answer);
      END LOOP;
    END LOOP;
  END LOOP;
END;
$case$;
SELECT * FROM pg_temp.check_fast_signup();
ROLLBACK;
