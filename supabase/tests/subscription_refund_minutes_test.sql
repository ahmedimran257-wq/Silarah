-- Synthetic billing events. Nothing survives the transaction.
BEGIN;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
SET LOCAL request.jwt.claim.role = 'service_role';

CREATE FUNCTION pg_temp.billing(u uuid, evt text, kind text, event_ms bigint, purchase_ms bigint, tx text)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.apply_revenuecat_subscription_and_minutes(u, u::text || evt, kind, event_ms,
    CASE WHEN kind IN ('REFUND','REVOCATION') THEN 'none' ELSE 'active' END,
    CASE WHEN kind NOT IN ('REFUND','REVOCATION') THEN now() + interval '30 days' END,
    'silarah_monthly:monthly', 'INR', 299, now() + interval '30 days', NULL, tx, purchase_ms);
$$;

DO $test$
DECLARE
  u uuid := gen_random_uuid();
  t bigint := floor(extract(epoch FROM now() - interval '10 seconds') * 1000);
  r jsonb;
  first_period timestamptz;
BEGIN
  INSERT INTO auth.users(id) VALUES (u);
  INSERT INTO public.users(id,email,gender,country_code) VALUES (u,u::text || '@qa.silarah.com','male','IN');
  PERFORM pg_temp.billing(u,'-buy','INITIAL_PURCHASE',t,t - 500,'purchase-A');
  SELECT period_start INTO STRICT first_period FROM private.call_wallet_state(u,true);
  UPDATE private.call_included_periods SET used_minutes=7 WHERE user_id=u AND period_start=first_period;

  -- A bookkeeping write inside the atomic RPC fails. The entitlement, event
  -- and minutes must all survive intact until the successful retry.
  INSERT INTO private.call_ledger(user_id,kind,provider_event_id)
  VALUES (u,'admin_adjust',u::text || '-refund:included');
  BEGIN
    PERFORM pg_temp.billing(u,'-refund','REFUND',t+100,t-500,'purchase-A');
    RAISE EXCEPTION 'expected the fixture ledger conflict';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  IF EXISTS (SELECT 1 FROM public.subscription_events WHERE provider_event_id=u::text||'-refund')
    OR (SELECT subscription_status FROM public.users WHERE id=u) <> 'active'
    OR (SELECT forfeited_at FROM private.call_included_periods WHERE user_id=u AND period_start=first_period) IS NOT NULL
    THEN RAISE EXCEPTION 'partial refund committed'; END IF;
  DELETE FROM private.call_ledger WHERE user_id=u AND provider_event_id=u::text||'-refund:included';

  r := pg_temp.billing(u,'-refund','REFUND',t+100,t-500,'purchase-A');
  IF r->>'reason' <> 'applied' OR NOT EXISTS (SELECT 1 FROM private.call_ledger
    WHERE user_id=u AND provider_event_id=u::text||'-refund:included' AND included_minutes_delta=-23)
    THEN RAISE EXCEPTION 'original 23 minutes were not removed'; END IF;
  r := pg_temp.billing(u,'-refund','REFUND',t+100,t-500,'purchase-A');
  IF r->>'reason' <> 'duplicate_event' OR (SELECT count(*) FROM private.call_ledger
    WHERE user_id=u AND kind='included_forfeit') <> 1 THEN RAISE EXCEPTION 'duplicate refund'; END IF;

  PERFORM pg_temp.billing(u,'-undo','REFUND_REVERSED',t+200,t-500,'purchase-A');
  PERFORM pg_temp.billing(u,'-undo','REFUND_REVERSED',t+200,t-500,'purchase-A');
  IF (SELECT included_remaining FROM private.call_wallet_state(u,true)) <> 23 OR
     (SELECT sum(included_minutes_delta) FROM private.call_ledger WHERE user_id=u AND kind='included_forfeit') <> 0
    THEN RAISE EXCEPTION 'reversal did not restore precisely the unused minutes'; END IF;
  r := pg_temp.billing(u,'-stale','REFUND',t+150,t-500,'purchase-A');
  IF r->>'reason' <> 'stale_event' OR (SELECT included_remaining FROM private.call_wallet_state(u,true)) <> 23
    THEN RAISE EXCEPTION 'stale delivery changed minutes'; END IF;
  PERFORM pg_temp.billing(u,'-same-time','REFUND',t+200,t-500,'purchase-A');
  PERFORM pg_temp.billing(u,'-same-time','REFUND',t+200,t-500,'purchase-A');
  IF (SELECT included_remaining FROM private.call_wallet_state(u,true)) <> 23
    THEN RAISE EXCEPTION 'redelivery of an equal-time stale refund changed minutes'; END IF;

  PERFORM pg_temp.billing(u,'-renew','RENEWAL',t+300,t+250,'purchase-B');
  r := pg_temp.billing(u,'-late','REFUND',t+400,t-500,'purchase-A');
  IF r->>'reason' <> 'historical_purchase' OR (SELECT included_remaining FROM private.call_wallet_state(u,true)) <> 23
    OR (SELECT subscription_status FROM public.users WHERE id=u) <> 'active'
    THEN RAISE EXCEPTION 'old purchase changed renewed entitlement'; END IF;
  PERFORM pg_temp.billing(u,'-revoke','REVOCATION',t+500,t+250,'purchase-B');
  IF NOT EXISTS (SELECT 1 FROM private.call_ledger WHERE user_id=u
    AND provider_event_id=u::text||'-revoke:included' AND included_minutes_delta=-23)
    THEN RAISE EXCEPTION 'current renewal was not forfeited'; END IF;

  -- Simulate an installed pre-350 webhook that already committed access
  -- and stopped before booking minutes. The next delivery repairs it once.
  PERFORM pg_temp.billing(u,'-new','INITIAL_PURCHASE',t+600,t+550,'purchase-C');
  -- In a transaction now() is fixed. Give this new run a distinct anchor,
  -- as it would have when the real events arrived at different times.
  UPDATE private.call_wallets SET included_anchor_at=now()-interval '1 millisecond'
    WHERE user_id=u;
  PERFORM private.call_wallet_state(u,true);
  -- Simulate a pre-350 sale with only its notification time left. An unknown
  -- earlier purchase must not match the later sale even if the plan is the same.
  UPDATE public.subscription_events SET call_purchase_key=NULL, store_purchased_at=NULL
    WHERE user_id=u AND provider_event_id=u::text||'-new';
  BEGIN
    PERFORM pg_temp.billing(u,'-missing','REFUND',t+650,t+540,'unknown-purchase');
    RAISE EXCEPTION 'unknown purchase matched an unrelated renewal';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'subscription_purchase_not_identified' THEN RAISE; END IF;
  END;
  PERFORM public.finance_record_store_event(jsonb_build_object('id',u::text||'-new',
    'app_user_id',u,'type','INITIAL_PURCHASE','product_id','silarah_monthly:monthly',
    'transaction_id','purchase-C','purchased_at_ms',t+550,'price',299,'currency','INR'));
  PERFORM public.apply_revenuecat_subscription_event(u,u::text||'-legacy','REFUND',t+700,
    'none',NULL,'silarah_monthly:monthly','INR',-299,now(),NULL);
  PERFORM pg_temp.billing(u,'-legacy','REFUND',t+700,t+550,'purchase-C');
  PERFORM pg_temp.billing(u,'-legacy','REFUND',t+700,t+550,'purchase-C');
  IF (SELECT count(*) FROM private.call_ledger WHERE user_id=u
    AND provider_event_id=u::text||'-legacy:included' AND included_minutes_delta=-30) <> 1
    THEN RAISE EXCEPTION 'interrupted legacy delivery was not completed exactly once'; END IF;
  -- A completed pre-350 refund left the period unkeyed. Match its finance
  -- record and ledger entry before restoring it after a reversal.
  UPDATE private.call_included_periods SET forfeited_purchase_key=NULL
    WHERE user_id=u AND period_start=now()-interval '1 millisecond';
  PERFORM public.finance_record_store_event(jsonb_build_object('id',u::text||'-legacy',
    'app_user_id',u,'type','CANCELLATION','product_id','silarah_monthly:monthly',
    'transaction_id','purchase-C','event_timestamp_ms',t+700,'price',-299,'currency','INR'));
  PERFORM pg_temp.billing(u,'-legacy-undo','REFUND_REVERSED',t+750,t+550,'purchase-C');
  IF NOT EXISTS (SELECT 1 FROM private.call_ledger WHERE user_id=u
    AND provider_event_id=u::text||'-legacy-undo:included' AND included_minutes_delta=30)
    THEN RAISE EXCEPTION 'legacy reversal did not restore the matched minutes'; END IF;
END;
$test$;
SELECT '1..1';
SELECT 'ok 1 - rollback, retry, duplicate, reversal, stale event, later renewal, revocation';
SELECT 'passed: rollback, retry, duplicate, reversal, stale event, later renewal, revocation' AS result;
ROLLBACK;
