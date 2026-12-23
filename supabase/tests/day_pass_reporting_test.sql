-- A disposable staff session, two matching prices and an expiring pass.
-- Every mutation is rolled back. No push, email, Play charge or staff grant survives.
BEGIN;
SELECT '1..1';
DO $tests$
DECLARE
  boss uuid := gen_random_uuid();
  u uuid := gen_random_uuid();
  t bigint := floor(extract(epoch FROM now()) * 1000) - 60000;
  e bigint := t + 86400000;
  initial jsonb;
  checks jsonb;
  wallet jsonb;
  mrr numeric;
  review_before integer;
  review_rows jsonb;
  rec record;
  initial_gross numeric;
  gross numeric;
BEGIN
  IF has_table_privilege('authenticated','private.admin_paid_access','SELECT') OR
     has_table_privilege('anon','private.admin_premium_sales','SELECT') OR
     has_table_privilege('authenticated','private.day_pass_refund_review','SELECT')
    THEN RAISE EXCEPTION 'exposed private data'; END IF;
  INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at,raw_app_meta_data,raw_user_meta_data)
    VALUES (boss,'authenticated','authenticated',boss||'@qa.silarah.com',now(),now(),now(),'{}','{}'),
           (u,'authenticated','authenticated',u||'@qa.silarah.com',now(),now(),now(),'{}','{}');
  INSERT INTO auth.sessions(id,user_id,created_at,updated_at,aal) VALUES (boss,boss,now(),now(),'aal2');
  INSERT INTO public.admin_memberships(user_id,role,status) VALUES (boss,'super_admin','active');
  INSERT INTO public.users(id,email,gender,country_code,timezone)
    VALUES (u,u||'@qa.silarah.com','male','IN','Asia/Kolkata');
  INSERT INTO public.profiles(user_id,first_name,last_name,date_of_birth,gender,country_code,visibility,onboarding_completed,city_id)
    VALUES (u,'Day','Fixture',date '1994-01-01','male','IN','visible',true,
    (SELECT c.id FROM public.cities c JOIN public.regions r ON r.id=c.region_id WHERE r.country_code='IN' LIMIT 1));
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',boss,'role','authenticated','aal','aal1','session_id',boss)::text,true);
  BEGIN
    PERFORM public.admin_subscription_summary();
    RAISE EXCEPTION 'MFA missing';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  IF EXISTS (SELECT FROM public.admin_subscribers()) THEN RAISE EXCEPTION 'MFA list'; END IF;
  BEGIN
    PERFORM public.admin_finance_transactions(current_date-2,current_date,'pass_review');
    RAISE EXCEPTION 'finance MFA missing';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',boss,'role','authenticated','aal','aal2','session_id',boss)::text,true);
  initial := public.admin_subscription_summary();
  SELECT coalesce(sum((r->>'gross')::numeric),0) INTO initial_gross FROM jsonb_array_elements(initial->'revenue') r WHERE r->>'currency'='INR';
  wallet := public.admin_finance_overview(current_date-2,current_date);
  mrr := (wallet#>>'{subscribers,mrr_estimate}')::numeric;
  review_before := (wallet#>>'{data_quality,pass_review}')::integer;
  PERFORM set_config('request.jwt.claim.role','service_role',true);
  PERFORM public.apply_day_pass(u,u::text,'INITIAL_PURCHASE',t,t,e);
  PERFORM public.apply_day_pass(u,u::text,'INITIAL_PURCHASE',t,t,e);
  PERFORM set_config('request.jwt.claim.role','authenticated',true);
  INSERT INTO private.finance_transactions(provider_event_id,occurred_at,user_id,kind,product_kind,product_id,event_type,currency,amount,environment,excluded,excluded_reason)
  VALUES
    (u||'-pass',now(),u,'subscription_new','premium','silarah_day_pass:day-pass','INITIAL_PURCHASE','INR',15,'PRODUCTION',false,null),
    (u||'-sandbox',now(),u,'subscription_new','premium','silarah_day_pass:day-pass','INITIAL_PURCHASE','INR',15,'SANDBOX',false,null),
    (u||'-excluded',now(),u,'subscription_new','premium','silarah_day_pass:day-pass','INITIAL_PURCHASE','INR',15,'PRODUCTION',true,'QA'),
    (u||'-minutes',now(),u,'pack_sale','call_pack','silarah_calls_20','NON_RENEWING_PURCHASE','INR',19,'PRODUCTION',false,null);
  checks := public.admin_subscription_summary();
  SELECT coalesce(sum((r->>'gross')::numeric),0) INTO gross FROM jsonb_array_elements(checks->'revenue') r WHERE r->>'currency'='INR';
  IF gross IS DISTINCT FROM initial_gross+15 OR (checks->>'dayPasses')::int IS DISTINCT FROM (initial->>'dayPasses')::int+1
    OR checks->'active' IS DISTINCT FROM initial->'active' THEN RAISE EXCEPTION 'aggregate'; END IF;
  wallet := public.admin_finance_overview(current_date-2,current_date);
  IF (wallet#>>'{subscribers,mrr_estimate}')::numeric IS DISTINCT FROM mrr
    OR wallet#>'{subscribers,dayPasses}' IS DISTINCT FROM checks->'dayPasses' THEN RAISE EXCEPTION 'recurring revenue'; END IF;
  IF public.admin_dashboard_overview()#>'{metrics,dayPasses}' IS DISTINCT FROM checks->'dayPasses' THEN RAISE EXCEPTION 'dashboard'; END IF;
  SELECT * INTO STRICT rec FROM public.admin_subscribers() WHERE user_id=u;
  IF rec.total_paid<>15 OR rec.subscription_status<>'day_pass' OR rec.product_id<>'silarah_day_pass:day-pass'
    OR rec.subscription_expires_at IS DISTINCT FROM to_timestamp(e/1000.0) THEN RAISE EXCEPTION 'subscriber'; END IF;
  IF public.admin_member_account_state(u)->>'paidStatus' IS DISTINCT FROM 'day_pass'
    OR (public.admin_member_account_state(u)->>'paidUntil')::timestamptz IS DISTINCT FROM to_timestamp(e/1000.0)
    OR public.admin_member_review(u)->>'subscriptionStatus' IS DISTINCT FROM 'day_pass'
    OR (SELECT subscription_status FROM public.admin_user_directory_keyset(u::text) WHERE user_id=u) IS DISTINCT FROM 'day_pass'
    OR (SELECT subscription_status FROM public.admin_user_directory_page(u::text) WHERE user_id=u) IS DISTINCT FROM 'day_pass'
    OR (SELECT subscription_status FROM public.admin_user_directory(u::text) WHERE user_id=u) IS DISTINCT FROM 'day_pass'
    THEN RAISE EXCEPTION 'staff detail'; END IF;
  UPDATE public.users SET subscription_status='active',subscription_expires_at=now()+interval '30 days' WHERE id=u;
  IF (SELECT count(*) FROM public.admin_subscribers() WHERE user_id=u)<>1
    OR public.admin_subscription_summary()->'dayPasses' IS DISTINCT FROM initial->'dayPasses'
    OR public.admin_member_account_state(u)->>'paidStatus' IS DISTINCT FROM 'active' THEN RAISE EXCEPTION 'overlap'; END IF;
  UPDATE public.users SET subscription_expires_at=now()-interval '1 minute' WHERE id=u;
  IF public.admin_member_account_state(u)->>'paidStatus' IS DISTINCT FROM 'day_pass' THEN RAISE EXCEPTION 'expired monthly'; END IF;
  PERFORM set_config('request.jwt.claim.role','service_role',true);
  PERFORM public.apply_day_pass(u,u::text,'REFUND',t+20000,t,NULL);
  PERFORM set_config('request.jwt.claim.role','authenticated',true);
  IF EXISTS (SELECT FROM public.admin_subscribers() WHERE user_id=u)
     OR public.admin_member_account_state(u)->>'paidStatus' IS DISTINCT FROM 'none' THEN RAISE EXCEPTION 'refunded'; END IF;
  UPDATE private.finance_transactions SET store='PLAY_STORE',transaction_id=u::text
    WHERE user_id=u AND product_id='silarah_day_pass:day-pass';
  review_rows := public.admin_finance_transactions(current_date-2,current_date,'pass_review',u::text);
  wallet := public.admin_finance_overview(current_date-2,current_date);
  IF (review_rows->>'total')::int IS DISTINCT FROM 1 OR
     (review_rows#>>'{rows,0,pass_review}')::boolean IS DISTINCT FROM true OR
     (review_rows->>'sum')::numeric IS DISTINCT FROM 15 OR
     (wallet#>>'{data_quality,pass_review}')::int IS DISTINCT FROM review_before+1 THEN
    RAISE EXCEPTION 'Missing order review or leaked test transaction';
  END IF;
  -- A delayed event can arrive after the original deadline. An unchanged
  -- deadline is a normal expiration even though access is revoked too.
  UPDATE private.day_pass_receipts SET ended_early=false,last_event_ms=e WHERE user_id=u;
  IF EXISTS (SELECT 1 FROM private.day_pass_refund_review v JOIN private.finance_transactions f USING(id) WHERE f.user_id=u)
    THEN RAISE EXCEPTION 'Natural expiration counted'; END IF;
  PERFORM set_config('request.jwt.claim.role','service_role',true);
  PERFORM public.apply_day_pass(u,u::text,'EXPIRATION',e+50000,t,e-90000);
  PERFORM set_config('request.jwt.claim.role','authenticated',true);
  IF (public.admin_finance_transactions(current_date-2,current_date,'pass_review',u::text,true)->>'total')::int IS DISTINCT FROM 2
    THEN RAISE EXCEPTION 'Delayed early expiration missing'; END IF;
  INSERT INTO private.finance_transactions(provider_event_id,occurred_at,user_id,kind,product_kind,product_id,event_type,currency,amount,environment,store,transaction_id)
  VALUES (u||'-refund',now(),u,'refund','premium','silarah_day_pass:day-pass','CANCELLATION','INR',-15,'PRODUCTION','PLAY_STORE',u::text);
  IF (public.admin_finance_transactions(current_date-2,current_date,'pass_review',u::text)->>'total')::int IS DISTINCT FROM 0 OR
     (public.admin_finance_transactions(current_date-2,current_date,'pass_review',u::text,true)->>'total')::int IS DISTINCT FROM 1
    THEN RAISE EXCEPTION 'Matched refund did not clear correct environment'; END IF;
  UPDATE private.day_pass_receipts SET revoked=false,ends_at=now() WHERE user_id=u;
  IF EXISTS (SELECT FROM private.admin_paid_access WHERE user_id=u) THEN RAISE EXCEPTION 'expired'; END IF;
END;
$tests$;
SELECT 'PASS: MFA, status, deadline, sales, packs, exclusions, MRR, overlap, refund, expiry' AS result;
SELECT 'ok 1 - day pass reporting' AS tap;
ROLLBACK;
