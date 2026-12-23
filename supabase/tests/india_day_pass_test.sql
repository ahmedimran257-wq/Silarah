-- Run only on staging after 374. All receipts, members and wallet rows roll back.
BEGIN;
SELECT '1..1';
SET LOCAL request.jwt.claim.role = 'service_role';
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
DO $test$
DECLARE
  u uuid := gen_random_uuid();
  other_id uuid := gen_random_uuid();
  tx text := u::text;
  t bigint := floor(extract(epoch FROM now()) * 1000) - 10000;
  e bigint := t + 86400000;
  w record;
  snapshot jsonb;
  src text;
  deadline timestamptz;
  match_key uuid;
  request_key uuid := gen_random_uuid();
  held integer;
  settled record;
BEGIN
  IF has_function_privilege('authenticated','public.apply_day_pass(uuid,text,text,bigint,bigint,bigint)','EXECUTE')
    OR has_function_privilege('anon','public.apply_day_pass(uuid,text,text,bigint,bigint,bigint)','EXECUTE')
    OR has_function_privilege('service_role','public.apply_day_pass(uuid,text,text,bigint,bigint,bigint)','EXECUTE')
    THEN RAISE EXCEPTION 'receipt grants'; END IF;
  INSERT INTO auth.users(id) VALUES (u),(other_id);
  INSERT INTO public.users(id,email,gender,country_code)
    VALUES (u,tx||'@qa.silarah.com','male','IN'),
           (other_id,other_id::text||'@qa.silarah.com','female','IN');
  PERFORM private.assert_outgoing_chat_entitlement(other_id);
  BEGIN
    PERFORM private.assert_outgoing_chat_entitlement(u);
    RAISE EXCEPTION 'free male could message';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN IF SQLERRM <> 'subscription_required' THEN RAISE; END IF; END;
  BEGIN
    PERFORM public.apply_day_pass(u,tx,'INITIAL_PURCHASE',t,t,e+1);
    RAISE EXCEPTION 'overlong';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN IF SQLERRM <> 'invalid_day_pass_period' THEN RAISE; END IF; END;
  PERFORM public.apply_day_pass(u,tx||'-expired','INITIAL_PURCHASE',t-86400000,t-86400000,t);
  IF public.has_active_premium(u) THEN RAISE EXCEPTION 'grace leaked'; END IF;
  PERFORM public.apply_day_pass(u,tx||'-early','REFUND',t+1,t,NULL);
  PERFORM public.apply_day_pass(u,tx||'-early','INITIAL_PURCHASE',t,t,e);
  IF public.has_active_premium(u) THEN RAISE EXCEPTION 'early refund lost'; END IF;
  PERFORM public.apply_day_pass(u,tx,'INITIAL_PURCHASE',t,t,e);
  PERFORM public.apply_day_pass(u,tx,'INITIAL_PURCHASE',t+1,t+1,e+1);
  IF private.current_premium_expiry(u) IS DISTINCT FROM to_timestamp(e/1000.0)
    OR NOT public.has_active_premium(u) THEN RAISE EXCEPTION 'expiry or replay'; END IF;
  PERFORM private.assert_outgoing_chat_entitlement(u);
  BEGIN
    PERFORM public.apply_day_pass(other_id,tx,'INITIAL_PURCHASE',t,t,e);
    RAISE EXCEPTION 'changed owner';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN IF SQLERRM <> 'day_pass_owner_mismatch' THEN RAISE; END IF; END;
  PERFORM set_config('request.jwt.claim.role','authenticated',true);
  PERFORM set_config('request.jwt.claim.sub',u::text,true);
  PERFORM set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',u)::text,true);
  SELECT source,expires_at INTO STRICT src,deadline FROM public.get_my_premium_entitlement() WHERE is_active;
  snapshot := public.get_my_call_wallet();
  IF src <> 'day_pass' OR deadline IS DISTINCT FROM to_timestamp(e/1000.0)
    OR NOT (snapshot @> '{"can_buy_packs":true,"premium":true,"included_granted":0,"available_minutes":0,"will_renew":false}')
    OR (snapshot->>'premium_until')::timestamptz IS DISTINCT FROM deadline
    THEN RAISE EXCEPTION 'wrong member view'; END IF;
  PERFORM set_config('request.jwt.claim.role','service_role',true);
  PERFORM set_config('request.jwt.claims','{"role":"service_role"}',true);
  PERFORM private.call_credit_pack(u,tx||'-pack',tx||'-pack','silarah_calls_20',NULL);
  PERFORM private.call_credit_pack(u,tx||'-pack',tx||'-pack','silarah_calls_20',NULL);
  SELECT * INTO STRICT w FROM private.call_wallet_state(u,true);
  IF w.available_minutes <> 20 OR w.included_granted <> 0 OR w.period_end IS NOT NULL
    THEN RAISE EXCEPTION 'pack not usable or allowance leaked'; END IF;
  PERFORM public.apply_day_pass(u,tx,'REFUND',t+100,t,t+100);
  SELECT * INTO STRICT w FROM private.call_wallet_state(u,true);
  IF w.premium OR w.available_minutes <> 0 OR w.pack_minutes <> 20 THEN RAISE EXCEPTION 'refund'; END IF;
  PERFORM public.apply_day_pass(u,tx,'REFUND_REVERSED',t+200,t,e);
  PERFORM public.apply_day_pass(u,tx,'REFUND',t+101,t,t+101);
  IF (SELECT available_minutes FROM private.call_wallet_state(u,true)) <> 20 THEN RAISE EXCEPTION 'stale refund'; END IF;
  PERFORM public.apply_day_pass(u,tx,'REVOCATION',t+300,t,t+300);
  PERFORM public.apply_day_pass(u,tx||'-new','INITIAL_PURCHASE',t+500,t+500,e+500);
  PERFORM public.apply_day_pass(u,tx,'EXPIRATION',t+600,t,t+300);
  IF private.day_pass_until(u) IS DISTINCT FROM to_timestamp((e+500)/1000.0)
    OR EXISTS (SELECT FROM private.call_included_periods WHERE user_id=u)
    OR (SELECT available_minutes FROM private.call_wallet_state(u,true)) <> 20
    THEN RAISE EXCEPTION 'repurchase'; END IF;
  -- A call with no allowance must reserve only packs. Charge three minutes
  -- and return the rest to the same wallet without creating a free period.
  INSERT INTO public.matches(user_a,user_b,status,guardian_approved)
    VALUES (least(u,other_id),greatest(u,other_id),'active',true) RETURNING id INTO match_key;
  INSERT INTO private.call_requests(id,match_id,caller_id,callee_id,status)
    VALUES (request_key,match_key,u,other_id,'accepted');
  INSERT INTO private.call_sessions(request_id,stream_call_id,match_id,caller_id,callee_id,status,hold_minutes,max_duration_seconds)
    VALUES (request_key,replace(request_key::text,'-',''),match_key,u,other_id,'creating',0,60);
  held := private.call_place_hold(request_key,u);
  IF held < 3 OR held > 20 OR NOT EXISTS (SELECT FROM private.call_holds
      WHERE request_id=request_key AND included_minutes=0 AND pack_minutes=held)
    THEN RAISE EXCEPTION 'pack hold'; END IF;
  UPDATE private.call_sessions SET status='ended',hold_minutes=held,max_duration_seconds=held*60
    WHERE request_id=request_key;
  SELECT * INTO STRICT settled FROM private.call_release_holds(request_key,3,'day pass test');
  IF settled.charged_included <> 0 OR settled.charged_pack <> 3
    OR (SELECT available_minutes FROM private.call_wallet_state(u,true)) <> 17
    OR EXISTS (SELECT FROM private.call_included_periods WHERE user_id=u)
    THEN RAISE EXCEPTION 'pack charge or release'; END IF;
  UPDATE public.users SET subscription_status='active',subscription_expires_at=now()+interval '30 days' WHERE id=u;
  SELECT * INTO STRICT w FROM private.call_wallet_state(u,true);
  IF w.included_granted <= 0 OR w.available_minutes <> 17 + w.included_granted THEN RAISE EXCEPTION 'monthly'; END IF;
  PERFORM public.apply_day_pass(u,tx||'-new','REFUND',t+700,t+500,NULL);
  IF NOT public.has_active_premium(u) OR (SELECT available_minutes FROM private.call_wallet_state(u,true)) <> w.available_minutes
    THEN RAISE EXCEPTION 'monthly lost'; END IF;
END;
$test$;
SELECT 'day pass, chat, pack hold and settlement, monthly overlap, replay and refund checks passed' AS result;
SELECT 'ok 1 - india day pass' AS tap;
ROLLBACK;
