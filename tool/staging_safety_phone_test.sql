-- Synthetic rollback test for tool/staging_safety_phone.sql. No live registration
-- is changed. Only an uncommitted synthetic page is claimed and removed.
BEGIN;
DO $check$
DECLARE
  uid uuid:=gen_random_uuid(); reg uuid:=gen_random_uuid(); did text:=gen_random_uuid()::text;
  fake text:=gen_random_uuid()::text; pid bigint; claim jsonb;
BEGIN
 IF NOT EXISTS (SELECT FROM pg_attribute WHERE attrelid='private.staff_alert_emails'::regclass
                  AND attname='sandboxed_at' AND atthasdef) OR
    NOT EXISTS(SELECT FROM private.staging_safety_window WHERE until_at>now())
 THEN RAISE EXCEPTION 'active staging trial required'; END IF;
 IF has_function_privilege('authenticated','public.claim_staging_safety_push()','execute') OR
    has_function_privilege('anon','public.complete_staging_safety_push(bigint[])','execute')
 THEN RAISE EXCEPTION 'unexpected privileges'; END IF;
 PERFORM set_config('request.jwt.claim.role','service_role',true);
 INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at,raw_app_meta_data,raw_user_meta_data)
 VALUES(uid,'authenticated','authenticated',uid::text||'@staging.invalid',now(),now(),now(),'{}','{}');
 INSERT INTO public.users(id,email,gender,country_code,timezone,subscription_status)
 VALUES(uid,NULL,'female','IN','Asia/Kolkata','none');
 INSERT INTO public.user_fcm_tokens(id,user_id,device_id,fcm_token,platform)
 VALUES(reg,uid,did,fake,'android');
 UPDATE private.staging_safety_window SET last_wake=now();
 DELETE FROM private.staging_safety_phone;
 INSERT INTO private.staging_safety_phone(registration,member_id,device_digest,token_digest,armed_at)
 VALUES(reg,uid,extensions.digest(did,'sha256'),extensions.digest(fake,'sha256'),now());
 IF public.claim_staging_safety_push() IS NOT NULL THEN RAISE EXCEPTION 'unexpected replay'; END IF;
 INSERT INTO private.staff_alert_emails(alert_key,message) VALUES('urgent_email_report','Synthetic QA case') RETURNING id INTO pid;
 claim:=public.claim_staging_safety_push();
 IF claim->>'token' IS DISTINCT FROM fake OR claim->'ids' IS DISTINCT FROM jsonb_build_array(pid)
 THEN RAISE EXCEPTION 'wrong target'; END IF;
 IF public.claim_staging_safety_push() IS NOT NULL THEN RAISE EXCEPTION 'duplicate dispatch'; END IF;
 UPDATE private.staging_safety_pages SET push_claimed_at=now()-interval '4 min' WHERE id=pid;
 IF public.claim_staging_safety_push() IS NULL THEN RAISE EXCEPTION 'missed retry'; END IF;
 PERFORM public.complete_staging_safety_push(ARRAY[pid]);
 IF public.claim_staging_safety_push() IS NOT NULL OR NOT EXISTS(SELECT FROM private.staging_safety_pages
   WHERE id=pid AND push_attempts=2 AND push_accepted_at IS NOT NULL AND accepted_at IS NULL)
 THEN RAISE EXCEPTION 'mail and push must be independent'; END IF;
 UPDATE public.user_fcm_tokens SET updated_at=clock_timestamp() WHERE id=reg;
 IF NOT EXISTS(SELECT FROM private.staging_safety_phone) THEN RAISE EXCEPTION 'timestamp refresh unpaired device'; END IF;
 UPDATE public.user_fcm_tokens SET fcm_token=gen_random_uuid()::text WHERE id=reg;
 IF EXISTS(SELECT FROM private.staging_safety_phone) THEN RAISE EXCEPTION 'token change retained pairing'; END IF;
 INSERT INTO private.staging_safety_phone(registration,member_id,device_digest,token_digest,armed_at)
 SELECT reg,uid,extensions.digest(did,'sha256'),extensions.digest(fcm_token,'sha256'),now() FROM public.user_fcm_tokens WHERE id=reg;
 DELETE FROM public.user_fcm_tokens WHERE id=reg;
 INSERT INTO private.staff_alert_emails(alert_key,message) VALUES('urgent_email_report','Signed out QA');
 IF EXISTS(SELECT FROM private.staging_safety_phone) OR public.claim_staging_safety_push() IS NOT NULL
 THEN RAISE EXCEPTION 'signout retained pairing'; END IF;
END $check$;
SELECT 'pass' as phone_checks;
ROLLBACK;
