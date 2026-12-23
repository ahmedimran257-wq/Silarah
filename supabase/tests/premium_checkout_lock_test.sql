-- Synthetic principals only. No Play requests and no permanent fixtures.
BEGIN;
SELECT '1..1';
DO $test$
DECLARE
  u uuid:=gen_random_uuid();
  v uuid:=gen_random_uuid();
  a jsonb;
  b jsonb;
  t bigint:=floor(extract(epoch FROM now())*1000)-60000;
  monthly text:='silarah_monthly';
  quarterly text:='silarah_three_month';
  pass text:='silarah_day_pass';
  pack text:='silarah_calls_20';
  evt jsonb;
  deadline timestamptz:=now()+interval '1 month';
BEGIN
  IF has_table_privilege('authenticated','private.store_checkout_locks','SELECT')
    OR has_function_privilege('anon','public.begin_store_checkout(uuid,text,text)','EXECUTE')
    OR has_function_privilege('anon','public.finish_store_checkout(uuid,uuid,text)','EXECUTE')
    OR NOT has_function_privilege('authenticated','public.begin_store_checkout(uuid,text,text)','EXECUTE')
    THEN RAISE EXCEPTION 'invalid grants'; END IF;
  INSERT INTO auth.users(id) VALUES (u),(v);
  INSERT INTO public.users(id,email,gender,country_code) VALUES
    (u,u||'@qa.silarah.com','male','IN'),(v,v||'@qa.silarah.com','female','IN');
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  BEGIN
    PERFORM public.begin_store_checkout(v,pass,'buy');
    RAISE EXCEPTION 'wrong principal';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN
    PERFORM public.begin_store_checkout(u,pass,'switch');
    RAISE EXCEPTION 'switched to pass';
  EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  BEGIN
    PERFORM public.begin_store_checkout(u,pack,'buy');
    RAISE EXCEPTION 'invalid lane';
  EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  IF public.begin_store_checkout(u,pack,'pack')->>'status'<>'unavailable'
    OR public.begin_store_checkout(u,monthly,'switch')->>'status'<>'unavailable'
    THEN RAISE EXCEPTION 'free account purchased pack or switch'; END IF;
  a:=public.begin_store_checkout(u,pass,'buy');
  IF a->>'status'<>'reserved' OR public.has_active_premium(u)
    OR public.begin_store_checkout(u,monthly,'buy')->>'status'<>'opening'
    OR public.begin_store_checkout(u,pass,'buy')->>'status'<>'opening'
    OR public.begin_store_checkout(u,quarterly,'switch')->>'status'<>'opening'
    OR public.finish_store_checkout(u,gen_random_uuid(),'cancelled')
    THEN RAISE EXCEPTION 'double checkout, grant or invalid release'; END IF;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',v,'role','authenticated')::text,true);
  IF public.finish_store_checkout(v,(a->>'lease')::uuid,'cancelled')
    THEN RAISE EXCEPTION 'cross-account release'; END IF;
  b:=public.begin_store_checkout(v,monthly,'buy');
  IF b->>'status'<>'reserved' THEN RAISE EXCEPTION 'other member blocked'; END IF;
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  IF NOT public.finish_store_checkout(u,(a->>'lease')::uuid,'cancelled')
    THEN RAISE EXCEPTION 'failed cancel'; END IF;
  b:=public.begin_store_checkout(u,quarterly,'buy');
  IF b->>'status'<>'reserved' OR public.finish_store_checkout(u,(a->>'lease')::uuid,'cancelled')
    THEN RAISE EXCEPTION 'late callback'; END IF;
  PERFORM public.finish_store_checkout(u,(b->>'lease')::uuid,'pending');
  IF public.begin_store_checkout(u,pass,'buy')->>'status'<>'pending' OR
    public.finish_store_checkout(u,(b->>'lease')::uuid,'cancelled')
    OR NOT EXISTS(SELECT FROM private.store_checkout_locks WHERE user_id=u AND expires_at>now()+interval '71 hours')
    THEN RAISE EXCEPTION 'pending payment lost'; END IF;
  UPDATE private.store_checkout_locks SET expires_at=now()-interval '1 second' WHERE user_id=u;
  a:=public.begin_store_checkout(u,pass,'buy');
  PERFORM public.finish_store_checkout(u,(a->>'lease')::uuid,'unknown');
  IF public.begin_store_checkout(u,monthly,'buy')->>'status'<>'unknown'
    THEN RAISE EXCEPTION 'unconfirmed'; END IF;
  UPDATE private.store_checkout_locks SET expires_at=now()-interval '1 second' WHERE user_id=u;
  a:=public.begin_store_checkout(u,pass,'buy');
  UPDATE private.store_checkout_locks SET expires_at=now()-interval '1 second' WHERE user_id=u;
  b:=public.begin_store_checkout(u,pass,'buy');
  IF a->>'lease'=b->>'lease' OR public.finish_store_checkout(u,(a->>'lease')::uuid,'cancelled')
    THEN RAISE EXCEPTION 'stale lease'; END IF;
  PERFORM public.finish_store_checkout(u,(b->>'lease')::uuid,'confirmed');
  IF public.has_active_premium(u) OR public.begin_store_checkout(u,monthly,'buy')->>'status'<>'confirmed'
    THEN RAISE EXCEPTION 'client access or duplicate pending'; END IF;
  evt:=jsonb_build_object('id',u||'-pack','type','NON_RENEWING_PURCHASE','app_user_id',u,'transaction_id',u||'-pack',
     'store','PLAY_STORE','product_id',pack,'price_in_purchased_currency',19,'currency','INR','environment','SANDBOX',
     'purchased_at_ms',t);
  PERFORM public.finance_record_store_event(evt);
  PERFORM public.finance_record_store_event(evt||jsonb_build_object('id',u||'-late','type','INITIAL_PURCHASE',
    'product_id',pass||':day-pass','transaction_id',u||'-late'));
  IF public.begin_store_checkout(u,monthly,'buy')->>'status'<>'confirmed'
    THEN RAISE EXCEPTION 'old or unrelated order unlocked checkout'; END IF;
  -- Make the lease older than this synthetic purchase.
  UPDATE private.store_checkout_locks SET started_at=now()-interval '30 seconds' WHERE user_id=u;
  PERFORM set_config('request.jwt.claim.role','service_role',true);
  PERFORM public.apply_day_pass(u,u||'-day','INITIAL_PURCHASE',t+50000,t+50000,t+86450000);
  PERFORM public.finance_record_store_event(evt||jsonb_build_object('id',u||'-day','type','INITIAL_PURCHASE',
    'product_id',pass||':day-pass','transaction_id',u||'-day','purchased_at_ms',t+50000));
  PERFORM set_config('request.jwt.claim.role','authenticated',true);
  IF public.begin_store_checkout(u,monthly,'buy')->>'status'<>'active'
    OR public.begin_store_checkout(u,quarterly,'switch')->>'status'<>'unavailable'
    THEN RAISE EXCEPTION 'active pass allowed new purchase or switch'; END IF;
  a:=public.begin_store_checkout(u,pack,'pack');
  IF a->>'status'<>'reserved' OR public.begin_store_checkout(u,'silarah_calls_60','pack')->>'status'<>'opening'
    THEN RAISE EXCEPTION 'pack double charge'; END IF;
  PERFORM public.finish_store_checkout(u,(a->>'lease')::uuid,'confirmed');
  UPDATE private.store_checkout_locks SET started_at=now()-interval '30 seconds' WHERE user_id=u;
  PERFORM public.finance_record_store_event(evt||jsonb_build_object('id',u||'-pack2','transaction_id',u||'-pack2','purchased_at_ms',t+50000));
  IF public.begin_store_checkout(u,pack,'pack')->>'status'<>'confirmed'
    THEN RAISE EXCEPTION 'released before pack credit'; END IF;
  PERFORM private.call_credit_pack(u,u||'-pack2',u||'-pack2',pack,NULL);
  b:=public.begin_store_checkout(u,pack,'pack');
  IF b->>'status'<>'reserved' THEN RAISE EXCEPTION 'confirmed pack stopped next purchase'; END IF;
  PERFORM public.finish_store_checkout(u,(b->>'lease')::uuid,'cancelled');
  PERFORM set_config('request.jwt.claim.role','service_role',true);
  PERFORM public.apply_day_pass(u,u||'-day','REFUND',t+51000,t+50000,NULL);
  PERFORM public.apply_revenuecat_subscription_and_minutes(u,u||'-rec','INITIAL_PURCHASE',t+52000,
    'active',deadline,monthly||':monthly','INR',299,deadline,NULL,u||'-renewal',t+52000);
  PERFORM set_config('request.jwt.claim.role','authenticated',true);
  IF public.begin_store_checkout(u,monthly,'switch')->>'status'<>'unavailable'
    THEN RAISE EXCEPTION 'same plan switch'; END IF;
  a:=public.begin_store_checkout(u,quarterly,'switch');
  IF a->>'status'<>'reserved' OR public.begin_store_checkout(u,pass,'buy')->>'status'<>'opening'
    THEN RAISE EXCEPTION 'upgrade collision'; END IF;
  PERFORM public.finish_store_checkout(u,(a->>'lease')::uuid,'cancelled');
  PERFORM set_config('request.jwt.claim.role','service_role',true);
  PERFORM public.apply_revenuecat_subscription_and_minutes(u,u||'-quarter','INITIAL_PURCHASE',t+54000,
    'active',deadline,quarterly||':three-month','INR',749,deadline,NULL,u||'-quarter',t+54000);
  PERFORM set_config('request.jwt.claim.role','authenticated',true);
  a:=public.begin_store_checkout(u,monthly,'switch');
  PERFORM public.finish_store_checkout(u,(a->>'lease')::uuid,'scheduled');
  IF public.begin_store_checkout(u,monthly,'switch')->>'status'<>'scheduled'
    OR public.begin_store_checkout(u,pack,'pack')->>'status'<>'reserved'
    THEN RAISE EXCEPTION 'scheduled switch or independent top-up'; END IF;
END;
$test$;
SELECT 'PASS: account binding, retries, pending, stale leases, receipt clocks, switches, packs and expiry' AS result;
SELECT 'ok 1 - premium checkout lock' AS tap;
ROLLBACK;
