-- Staging only. No HTTP, permanent transactions, users or staff grants.
BEGIN;
SELECT '1..1';
SET LOCAL request.jwt.claim.role = 'service_role';
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $test$
DECLARE
  u uuid:=gen_random_uuid();
  t bigint:=floor(extract(epoch FROM now())*1000)-60000;
  sale jsonb;
  proof jsonb;
  partial_proof jsonb;
  part jsonb:=jsonb_build_object('paise',700,'at',now()-interval '10 seconds');
  final_part jsonb:=jsonb_build_object('paise',800,'at',now());
  a text:='GPA.0000-0000-0000-00001';
  b text:=a||'..0';
  c text:=a||'..1';
  d text:=a||'..2';
  first_sale uuid;
  second_sale uuid;
  lease_id uuid;
  status text;
  w record;
  after_delete uuid;
BEGIN
  IF has_function_privilege('anon','public.claim_play_pass_checks(text)','EXECUTE')
    OR has_function_privilege('authenticated','public.finish_play_pass_check(uuid,uuid,jsonb)','EXECUTE')
    OR has_table_privilege('authenticated','private.play_pass_checks','SELECT')
    OR NOT has_function_privilege('service_role','public.finish_play_pass_check(uuid,uuid,jsonb)','EXECUTE')
    THEN RAISE EXCEPTION 'unsafe grants'; END IF;
  UPDATE private.play_pass_checks SET due_at=NULL;
  INSERT INTO auth.users(id) VALUES (u);
  INSERT INTO public.users(id,email,gender,country_code)
    VALUES (u,u||'@qa.silarah.com','male','IN');
  sale:=jsonb_build_object('id',u||'-sale','type','INITIAL_PURCHASE','app_user_id',u,
    'product_id','silarah_day_pass:day-pass','transaction_id',a,'original_transaction_id',a,
    'store','PLAY_STORE','environment','SANDBOX','currency','INR','country_code','IN',
    'price_in_purchased_currency',15,'price',0.2,'purchased_at_ms',t,'event_timestamp_ms',t);
  proof:=jsonb_build_object('state','refunded','order',a,'environment','SANDBOX',
    'refunds',jsonb_build_array(jsonb_build_object('paise',1500,'at',now())));
  PERFORM public.apply_day_pass(u,a,'INITIAL_PURCHASE',t,t,t+86400000);
  PERFORM public.finance_record_store_event(sale);
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-duplicate'));
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-other-env','environment','PRODUCTION'));
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-pack','product_id','silarah_calls_20','price_in_purchased_currency',19,
    'type','NON_RENEWING_PURCHASE'));
  SELECT sale_id,lease INTO STRICT first_sale,lease_id FROM public.claim_play_pass_checks('SANDBOX');
  IF EXISTS(SELECT FROM public.claim_play_pass_checks('SANDBOX')) THEN RAISE EXCEPTION 'double claim'; END IF;
  PERFORM public.apply_day_pass(u,a,'EXPIRATION',t+4000,t,t+3000);
  status := public.finish_play_pass_check(first_sale,lease_id,proof);
  IF status<>'stale'
    OR NOT EXISTS(SELECT FROM private.day_pass_refund_review WHERE id=first_sale)
    THEN RAISE EXCEPTION 'early expiry did not refresh job'; END IF;
  SELECT lease INTO STRICT lease_id FROM public.claim_play_pass_checks('SANDBOX');
  status := public.finish_play_pass_check(first_sale,lease_id,'{"state":"denied"}');
  IF status<>'denied'
    OR NOT EXISTS(SELECT FROM private.play_pass_checks WHERE sale_id=first_sale AND due_at>now())
    THEN RAISE EXCEPTION 'missing retry'; END IF;
  UPDATE private.play_pass_checks SET due_at=now() WHERE sale_id=first_sale;
  SELECT lease INTO STRICT lease_id FROM public.claim_play_pass_checks('SANDBOX');
  status := public.finish_play_pass_check(first_sale,lease_id,proof||jsonb_build_object('order',b));
  IF status<>'mismatch'
    OR EXISTS(SELECT FROM private.finance_transactions WHERE user_id=u AND kind='refund')
    THEN RAISE EXCEPTION 'premature or mismatched refund'; END IF;
  UPDATE private.play_pass_checks SET due_at=now() WHERE sale_id=first_sale;
  SELECT lease INTO STRICT lease_id FROM public.claim_play_pass_checks('SANDBOX');
  status := public.finish_play_pass_check(first_sale,lease_id,proof);
  IF status<>'refunded' THEN RAISE EXCEPTION 'full refund'; END IF;
  status := public.finish_play_pass_check(first_sale,lease_id,proof);
  IF status<>'stale'
    OR EXISTS(SELECT FROM private.day_pass_refund_review WHERE id=first_sale)
    THEN RAISE EXCEPTION 'full refund or replay'; END IF;
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-late','type','CANCELLATION',
    'price_in_purchased_currency',-15));
  SELECT lease INTO STRICT lease_id FROM public.claim_play_pass_checks('SANDBOX');
  PERFORM public.finish_play_pass_check(first_sale,lease_id,proof);
  IF (SELECT sum(amount) FROM private.finance_transactions WHERE user_id=u)<>34 OR
    (SELECT count(*) FROM private.finance_transactions WHERE user_id=u AND kind='refund')<>1 OR
    NOT EXISTS(SELECT FROM private.finance_transactions WHERE user_id=u AND kind='refund'
      AND source='google_play_orders' AND transaction_id=a AND environment='SANDBOX'
      AND amount=-15 AND amount_usd=-0.2 AND occurred_at=now())
    THEN RAISE EXCEPTION 'provider duplication or environment leakage'; END IF;

  -- Same-price purchases are independent. An active recurring plan keeps its
  -- allowance, and two distinct pack receipts add up only once each.
  PERFORM public.apply_day_pass(u,b,'INITIAL_PURCHASE',t+10000,t+10000,t+86410000);
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-b','transaction_id',b));
  PERFORM private.call_credit_pack(u,u||'-pack1',u||'-pack1','silarah_calls_20',NULL);
  PERFORM private.call_credit_pack(u,u||'-pack2',u||'-pack2','silarah_calls_20',NULL);
  PERFORM private.call_credit_pack(u,u||'-pack2',u||'-pack2','silarah_calls_20',NULL);
  SELECT * INTO STRICT w FROM private.call_wallet_state(u,true);
  IF w.available_minutes<>40 OR w.included_granted<>0 THEN RAISE EXCEPTION 'minute packs'; END IF;
  UPDATE public.users SET subscription_status='active',subscription_expires_at=now()+interval '30 days' WHERE id=u;
  SELECT * INTO STRICT w FROM private.call_wallet_state(u,true);
  IF w.included_granted<>30 OR w.available_minutes<>70 OR
    (SELECT count(*) FROM private.admin_paid_access WHERE user_id=u)<>1 OR
    (SELECT ends_at FROM private.admin_paid_access WHERE user_id=u)<>now()+interval '30 days'
    THEN RAISE EXCEPTION 'unexpected overlap or allowance'; END IF;
  SELECT sale_id,lease INTO STRICT second_sale,lease_id FROM public.claim_play_pass_checks('SANDBOX');
  status := public.finish_play_pass_check(second_sale,lease_id,jsonb_build_object('state','processed','order',b,'environment','SANDBOX'));
  IF status<>'processed'
    OR EXISTS(SELECT FROM private.finance_transactions WHERE user_id=u AND transaction_id=b AND kind='refund')
    THEN RAISE EXCEPTION 'charged sale incorrectly reversed'; END IF;
  partial_proof:=jsonb_build_object('order',b,'state','partial','environment','SANDBOX','refunds',jsonb_build_array(part));
  UPDATE private.play_pass_checks SET due_at=now() WHERE sale_id=second_sale;
  SELECT lease INTO STRICT lease_id FROM public.claim_play_pass_checks('SANDBOX');
  status := public.finish_play_pass_check(second_sale,lease_id,partial_proof);
  IF status<>'partial'
    THEN RAISE EXCEPTION 'partial refund'; END IF;
  UPDATE private.play_pass_checks SET due_at=now() WHERE sale_id=second_sale;
  SELECT lease INTO STRICT lease_id FROM public.claim_play_pass_checks('SANDBOX');
  status := public.finish_play_pass_check(second_sale,lease_id,proof||jsonb_build_object('order',b,
    'refunds',jsonb_build_array(part,final_part)));
  IF status<>'refunded' OR
    (SELECT sum(amount) FROM private.finance_transactions WHERE user_id=u AND transaction_id=b)<>0 OR
    (SELECT count(*) FROM private.finance_transactions WHERE user_id=u AND transaction_id=b)<>3 OR
    (SELECT available_minutes FROM private.call_wallet_state(u,true))<>70
    THEN RAISE EXCEPTION 'partial then full or wallet changed'; END IF;
  PERFORM public.apply_day_pass(u,b,'REFUND',t+11000,t+10000,NULL);
  IF NOT public.has_active_premium(u) OR (SELECT available_minutes FROM private.call_wallet_state(u,true))<>70
    THEN RAISE EXCEPTION 'refunded pass affected monthly or packs'; END IF;

  -- Provider reports the refund before the sale, then Google confirms it.
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-first-refund','type','CANCELLATION',
    'transaction_id',c,'price_in_purchased_currency',-15));
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-c','transaction_id',c));
  SELECT sale_id,lease INTO STRICT second_sale,lease_id FROM public.claim_play_pass_checks('SANDBOX') WHERE order_id=c;
  status := public.finish_play_pass_check(second_sale,lease_id,proof||jsonb_build_object('order',c));
  IF status<>'refunded'
    OR (SELECT count(*) FROM private.finance_transactions WHERE user_id=u AND transaction_id=c)<>2
    THEN RAISE EXCEPTION 'refund before sale'; END IF;
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-rev','type','REFUND_REVERSED','transaction_id',c));
  SELECT lease INTO STRICT lease_id FROM public.claim_play_pass_checks('SANDBOX') WHERE order_id=c;
  status := public.finish_play_pass_check(second_sale,lease_id,proof||jsonb_build_object('order',c));
  IF status<>'mismatch'
    OR (SELECT sum(amount) FROM private.finance_transactions WHERE user_id=u AND transaction_id=c)<>15
    THEN RAISE EXCEPTION 'stale proof overrode reversal'; END IF;
  PERFORM public.finance_record_store_event(sale||jsonb_build_object('id',u||'-d','transaction_id',d));
  UPDATE private.finance_transactions SET user_id=NULL WHERE provider_event_id=u||'-d';
  SELECT sale_id,lease INTO STRICT after_delete,lease_id FROM public.claim_play_pass_checks('SANDBOX') WHERE order_id=d;
  status := public.finish_play_pass_check(after_delete,lease_id,proof||jsonb_build_object('order',d));
  IF status<>'refunded'
    OR NOT EXISTS(SELECT FROM private.finance_transactions WHERE transaction_id=d AND user_id IS NULL AND kind='refund')
    THEN RAISE EXCEPTION 'receipt deletion lost refund'; END IF;
END;
$test$;
SELECT 'PASS: full, partial, replay, mixed sources, deleted customer, overlap, 2 packs, reversal and scheduling' AS result;
SELECT 'ok 1 - day pass refund reconciliation' AS tap;
ROLLBACK;
