-- Two real checkout paths at the same instant. No remote Play calls.
BEGIN;
SELECT '1..1';
DO $test$
DECLARE
 u uuid:=gen_random_uuid(); v uuid:=gen_random_uuid();
 a jsonb; b jsonb; result jsonb;
 h text:=encode(sha256(convert_to(u::text,'UTF8')),'base64');
 other_hash text:=encode(sha256(convert_to(v::text,'UTF8')),'base64');
 tx text:='GPA.0000-0000-0000-00001';
 tx2 text:='GPA.0000-0000-0000-00002';
 rpc text:='public.apply_verified_day_pass(text,text,bigint,bigint,bigint,text,bigint)';
 t bigint;
BEGIN
 IF has_table_privilege('authenticated','private.day_pass_checkouts','SELECT')
    OR has_function_privilege('anon',rpc,'EXECUTE') OR has_function_privilege('authenticated',rpc,'EXECUTE')
    OR NOT has_function_privilege('service_role',rpc,'EXECUTE') THEN RAISE EXCEPTION 'bad grants'; END IF;
 INSERT INTO auth.users(id) VALUES (u),(v);
 INSERT INTO public.users(id,email,gender,country_code) VALUES
    (u,u||'@qa.silarah.com','male','IN'),(v,v||'@qa.silarah.com','female','IN');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
 a:=public.begin_store_checkout(u,'silarah_day_pass','buy');
 PERFORM public.finish_store_checkout(u,(a->>'lease')::uuid,'unknown');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',v,'role','authenticated')::text,true);
 b:=public.begin_store_checkout(v,'silarah_day_pass','buy');
 t:=floor(extract(epoch FROM now())*1000);
 IF (SELECT count(*) FROM private.day_pass_checkouts WHERE user_id IN(u,v))<>2 THEN RAISE EXCEPTION 'capture'; END IF;
 BEGIN
   PERFORM public.apply_verified_day_pass(tx,'INITIAL_PURCHASE',t,t,t+300000,h,t);
   RAISE EXCEPTION 'accepted client grant';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM set_config('request.jwt.claims','{"role":"service_role"}',true);
 IF public.apply_verified_day_pass(tx,'INITIAL_PURCHASE',t,t,t+300000,NULL,NULL)->>'status'<>'verify'
   OR public.apply_verified_day_pass(tx,'INITIAL_PURCHASE',t,t,t+300000,'bad',t)->>'status'<>'unmatched'
   OR public.apply_verified_day_pass(tx,'INITIAL_PURCHASE',t,t-60000,t+300000,h,t-60000)->>'status'<>'unmatched'
   OR EXISTS(SELECT FROM private.day_pass_receipts WHERE user_id IN (u,v)) THEN RAISE EXCEPTION 'missing proof'; END IF;
 result:=public.apply_verified_day_pass(tx,'INITIAL_PURCHASE',t,t,t+300000,h,t);
 IF (result->>'owner')::uuid IS DISTINCT FROM u OR NOT public.has_active_premium(u) OR public.has_active_premium(v)
   THEN RAISE EXCEPTION 'incorrect grant'; END IF;
 IF public.apply_verified_day_pass(tx,'INITIAL_PURCHASE',t,t,t+300000,NULL,NULL)->>'owner'<>u::text
   OR public.apply_verified_day_pass(tx2,'INITIAL_PURCHASE',t,t,t+300000,h,t)->>'status'<>'unmatched'
   THEN RAISE EXCEPTION 'duplicate or reused checkout'; END IF;
 BEGIN
   PERFORM public.apply_verified_day_pass(tx,'RENEWAL',t+1,t,t+300000,other_hash,t);
   RAISE EXCEPTION 'owner changed';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN IF SQLERRM<>'day_pass_owner_mismatch' THEN RAISE; END IF; END;
 PERFORM public.apply_verified_day_pass(tx,'REFUND',t+10,t,NULL,NULL,NULL);
 PERFORM public.apply_verified_day_pass(tx,'INITIAL_PURCHASE',t,t,t+300000,NULL,NULL);
 IF public.has_active_premium(u) OR public.has_active_premium(v) THEN RAISE EXCEPTION 'revived after refund'; END IF;
 PERFORM public.apply_verified_day_pass(tx2,'EXPIRATION',t+20,t,t+300000,other_hash,t);
 PERFORM public.apply_verified_day_pass(tx2,'INITIAL_PURCHASE',t,t,t+300000,NULL,NULL);
 IF public.has_active_premium(v) THEN RAISE EXCEPTION 'late sale'; END IF;
 PERFORM public.apply_verified_day_pass(tx,'REFUND_REVERSED',t+30,t,t+300000,NULL,NULL);
 IF NOT public.has_active_premium(u) OR public.has_active_premium(v) THEN RAISE EXCEPTION 'wrong reversal'; END IF;
 PERFORM public.apply_verified_day_pass(tx,'EXPIRATION',t+40,t,t+300000,NULL,NULL);
 IF public.has_active_premium(u) OR public.has_active_premium(v) THEN RAISE EXCEPTION 'expiry'; END IF;
END;
$test$;
SELECT 'ok 1 - day pass ownership, restore, replay and expiry' AS tap;
ROLLBACK;
