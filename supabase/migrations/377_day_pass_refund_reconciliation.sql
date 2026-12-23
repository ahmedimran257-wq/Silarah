-- A shortened entitlement is a reason to query Play, never a money event.
-- Keep jobs attached to the immutable sale, even after a member deletes their
-- account. Store no Play tokens, addresses, raw orders or additional PII.
ALTER TABLE private.finance_transactions DROP CONSTRAINT finance_transactions_source_check,
  ADD CONSTRAINT finance_transactions_source_check CHECK
    (source IN ('history_import','revenuecat','google_play_orders'));

CREATE TABLE private.play_pass_checks (
  sale_id uuid PRIMARY KEY REFERENCES private.finance_transactions(id),
  due_at timestamptz DEFAULT now(),
  lease uuid,
  checked_at timestamptz,
  result text NOT NULL DEFAULT 'queued',
  early boolean NOT NULL DEFAULT false
);
ALTER TABLE private.play_pass_checks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.play_pass_checks FROM PUBLIC, anon, authenticated, service_role;
CREATE INDEX play_pass_due ON private.play_pass_checks(due_at) WHERE due_at IS NOT NULL;
CREATE INDEX play_pass_order ON private.finance_transactions(transaction_id,environment)
  WHERE store='PLAY_STORE' AND product_id='silarah_day_pass:day-pass';

-- Two providers can report the same money movement, even concurrently.
-- A Play order ID includes the renewal suffix. Never use the original order,
-- price, member or timestamp alone to identify a payment.
CREATE FUNCTION private.guard_play_pass_money()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
  sale_count int;
  last_kind text;
  last_time timestamptz;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(NEW.transaction_id,377));
  IF EXISTS (SELECT FROM private.finance_transactions WHERE provider_event_id=NEW.provider_event_id)
    THEN RETURN NULL; END IF;
  SELECT count(*) FILTER (WHERE kind IN ('subscription_new','subscription_renewal')),
    (array_agg(kind ORDER BY occurred_at DESC,recorded_at DESC) FILTER
      (WHERE kind IN ('refund','refund_reversed')))[1],
    max(occurred_at) FILTER (WHERE kind IN ('refund','refund_reversed'))
    INTO sale_count,last_kind,last_time
    FROM private.finance_transactions
    WHERE store=NEW.store AND transaction_id=NEW.transaction_id
      AND product_id=NEW.product_id AND environment=NEW.environment;
  IF NEW.kind IN ('subscription_new','subscription_renewal') AND sale_count>0
    THEN RETURN NULL; END IF;
  IF NEW.kind IN ('refund','refund_reversed') AND
    (last_kind=NEW.kind OR NEW.occurred_at<last_time) THEN
    -- A second negative event can also be a partial payment. Re-read the
    -- authoritative history before taking any further money off this sale.
    UPDATE private.play_pass_checks c SET due_at=now(),lease=NULL
      FROM private.finance_transactions t WHERE t.id=c.sale_id
        AND t.transaction_id=NEW.transaction_id AND t.environment=NEW.environment;
    RETURN NULL;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.guard_play_pass_money() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER guard_play_pass_money BEFORE INSERT ON private.finance_transactions
  FOR EACH ROW WHEN (NEW.store='PLAY_STORE' AND NEW.product_id='silarah_day_pass:day-pass'
    AND NEW.environment IN ('SANDBOX','PRODUCTION') AND NEW.source='revenuecat'
    AND NEW.transaction_id ~ '^GPA[.][0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{5}([.][.][0-9]+)?$')
  EXECUTE FUNCTION private.guard_play_pass_money();

CREATE FUNCTION private.queue_play_pass_check()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF TG_TABLE_NAME='day_pass_receipts' THEN
    UPDATE private.play_pass_checks c SET due_at=now(),early=NEW.revoked,lease=NULL
      FROM private.finance_transactions t WHERE t.id=c.sale_id
        AND t.user_id=NEW.user_id AND sha256(convert_to(t.transaction_id,'UTF8'))=NEW.transaction_hash;
  ELSIF NEW.kind IN ('subscription_new','subscription_renewal') THEN
    INSERT INTO private.play_pass_checks(sale_id,early)
    VALUES (NEW.id,EXISTS (SELECT FROM private.day_pass_refund_review WHERE id=NEW.id));
  ELSE
    UPDATE private.play_pass_checks c SET due_at=now(),lease=NULL
      FROM private.finance_transactions t WHERE t.id=c.sale_id
        AND t.transaction_id=NEW.transaction_id AND t.environment=NEW.environment;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.queue_play_pass_check() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER queue_pass_check AFTER INSERT ON private.finance_transactions
  FOR EACH ROW WHEN (NEW.store='PLAY_STORE' AND NEW.product_id='silarah_day_pass:day-pass'
    AND NEW.source='revenuecat' AND NOT NEW.excluded)
  EXECUTE FUNCTION private.queue_play_pass_check();
CREATE TRIGGER rush_pass_check AFTER INSERT OR UPDATE ON private.day_pass_receipts
  FOR EACH ROW WHEN (NEW.ended_early OR NOT NEW.revoked OR
    to_timestamp(NEW.last_event_ms/1000.0)<NEW.ends_at-interval '1 second')
  EXECUTE FUNCTION private.queue_play_pass_check();

INSERT INTO private.play_pass_checks(sale_id,early)
SELECT t.id,r.id IS NOT NULL FROM private.finance_transactions t
  LEFT JOIN private.day_pass_refund_review r ON r.id=t.id
  WHERE t.store='PLAY_STORE' AND t.product_id='silarah_day_pass:day-pass'
    AND t.kind IN ('subscription_new','subscription_renewal') AND NOT t.excluded;

-- Lease claims expire if a worker loses connectivity or is interrupted.
CREATE FUNCTION public.claim_play_pass_checks(p_environment text)
RETURNS TABLE (sale_id uuid, lease uuid, order_id text, paise bigint, currency text)
LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
  WITH batch AS (
    SELECT c.sale_id,t.transaction_id,t.amount,t.currency
    FROM private.play_pass_checks c JOIN private.finance_transactions t ON t.id=c.sale_id
    WHERE c.due_at<=now() AND NOT t.excluded AND t.environment=p_environment
      AND p_environment IN ('SANDBOX','PRODUCTION')
    ORDER BY c.due_at,c.sale_id LIMIT 20 FOR UPDATE OF c SKIP LOCKED
  )
  UPDATE private.play_pass_checks c SET lease=gen_random_uuid(),due_at=now()+interval '10 minutes'
    FROM batch b WHERE c.sale_id=b.sale_id
    RETURNING c.sale_id,c.lease,b.transaction_id,(b.amount*100)::bigint,b.currency;
$$;
REVOKE ALL ON FUNCTION public.claim_play_pass_checks(text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.claim_play_pass_checks(text) TO service_role;

-- Provider evidence is reduced to the exact order, amount and completion
-- time of each confirmed refund. All amounts are in integer paise.
CREATE FUNCTION public.finish_play_pass_check(p_sale uuid,p_lease uuid,p_evidence jsonb)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
  sale private.finance_transactions%ROWTYPE;
  job private.play_pass_checks%ROWTYPE;
  status text := coalesce(p_evidence->>'state','unavailable');
  prior numeric;
  total numeric := 0;
  part jsonb;
  delta bigint;
  stamp timestamptz;
  previous timestamptz;
  wake timestamptz;
  conflict boolean;
BEGIN
  SELECT * INTO STRICT sale FROM private.finance_transactions WHERE id=p_sale;
  PERFORM pg_advisory_xact_lock(hashtextextended(sale.transaction_id,377));
  SELECT * INTO job FROM private.play_pass_checks WHERE sale_id=p_sale AND lease=p_lease FOR UPDATE;
  IF NOT FOUND THEN RETURN 'stale'; END IF;
  IF status NOT IN ('processed','pending','refunded','partial','unavailable','denied','mismatch')
    THEN status:='mismatch'; END IF;
  IF sale.excluded OR sale.product_id IS DISTINCT FROM 'silarah_day_pass:day-pass'
    OR sale.store IS DISTINCT FROM 'PLAY_STORE' OR coalesce(sale.environment,'') NOT IN ('SANDBOX','PRODUCTION')
    OR sale.kind NOT IN ('subscription_new','subscription_renewal')
    OR sale.currency<>'INR' OR sale.amount<=0 OR sale.is_estimated
    OR sale.transaction_id IS NULL OR
      sale.transaction_id !~ '^GPA[.][0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{5}([.][.][0-9]+)?$'
    OR (status IN ('processed','refunded','partial','pending') AND
       (p_evidence->>'order' IS DISTINCT FROM sale.transaction_id
        OR p_evidence->>'environment' IS DISTINCT FROM sale.environment))
    THEN status:='mismatch'; END IF;

  IF status IN ('refunded','partial','processed') THEN
    SELECT coalesce(-sum(amount)*100,0),
           coalesce(bool_or(excluded OR currency<>sale.currency OR kind='refund_reversed'),false)
      INTO prior,conflict FROM private.finance_transactions
      WHERE store=sale.store AND environment=sale.environment AND transaction_id=sale.transaction_id
        AND product_id=sale.product_id AND kind IN ('refund','refund_reversed');
    IF conflict OR (status='processed' AND prior<>0) THEN status:='mismatch'; END IF;
  END IF;

  IF status IN ('refunded','partial') THEN
    -- Validate the entire sequence first. A prior RevenueCat payment must
    -- match an exact prefix. Never subtract a guessed difference.
    BEGIN
      IF jsonb_typeof(p_evidence->'refunds') IS DISTINCT FROM 'array' OR
        jsonb_array_length(p_evidence->'refunds') NOT BETWEEN 1 AND 100
        THEN RAISE EXCEPTION 'invalid refund list' USING ERRCODE='22023'; END IF;
      FOR part IN SELECT value FROM jsonb_array_elements(p_evidence->'refunds') LOOP
        delta := (part->>'paise')::bigint;
        stamp := (part->>'at')::timestamptz;
        IF (part->>'paise') !~ '^[0-9]+$' OR delta IS NULL OR delta<=0 OR stamp IS NULL OR stamp<sale.occurred_at-interval '1 minute'
          OR stamp>now()+interval '1 minute' OR stamp<previous
          OR (prior>total AND prior<total+delta) THEN status:='mismatch'; EXIT; END IF;
        previous:=stamp;
        total:=total+delta;
      END LOOP;
      IF total<prior OR total>sale.amount*100 OR (status='refunded')<>(total=sale.amount*100)
        THEN status:='mismatch'; END IF;
    EXCEPTION WHEN data_exception THEN status:='mismatch'; END;
  END IF;

  IF status IN ('refunded','partial') THEN
    total:=0;
    FOR part IN SELECT value FROM jsonb_array_elements(p_evidence->'refunds') LOOP
      delta := (part->>'paise')::bigint;
      total := total+delta;
      IF total<=prior THEN CONTINUE; END IF;
      INSERT INTO private.finance_transactions(
        provider_event_id,source,occurred_at,user_id,app_user_id,kind,product_kind,product_id,
        event_type,store,environment,country_code,currency,amount,amount_usd,store_tax_rate,
        store_commission_rate,period_type,renewal_number,offer_code,transaction_id,original_transaction_id
      ) VALUES (
        'play:refund:'||sale.environment||':'||sale.transaction_id||':'||total,
        'google_play_orders',(part->>'at')::timestamptz,sale.user_id,sale.app_user_id,
        'refund',sale.product_kind,sale.product_id,'PLAY_ORDER_REFUND',sale.store,sale.environment,
        sale.country_code,sale.currency,-delta/100.0,-abs(sale.amount_usd)*delta/(100*sale.amount),
        sale.store_tax_rate,sale.store_commission_rate,sale.period_type,sale.renewal_number,
        sale.offer_code,sale.transaction_id,sale.original_transaction_id
      );
    END LOOP;
  END IF;

  wake := CASE
    WHEN status='refunded' OR sale.excluded THEN NULL
    WHEN status IN ('unavailable','denied','pending') THEN now()+interval '15 minutes'
    WHEN status='mismatch' THEN now()+interval '1 day'
    WHEN job.early AND sale.occurred_at>now()-interval '2 days' THEN now()+interval '30 minutes'
    WHEN sale.occurred_at>now()-interval '2 days' THEN now()+interval '6 hours'
    WHEN sale.occurred_at>now()-interval '30 days' THEN now()+interval '1 day'
    WHEN sale.occurred_at>now()-interval '180 days' THEN now()+interval '7 days'
    ELSE NULL END;
  UPDATE private.play_pass_checks SET result=status,checked_at=now(),lease=NULL,due_at=wake WHERE sale_id=p_sale;
  RETURN status;
END;
$$;
REVOKE ALL ON FUNCTION public.finish_play_pass_check(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.finish_play_pass_check(uuid,uuid,jsonb) TO service_role;

-- Retain the MFA-protected admin review as a fallback for unavailable,
-- conflicting and unresolved orders. Do not flag a verified ordinary expiry.
ALTER VIEW private.day_pass_refund_review RENAME TO day_pass_early_review;
CREATE VIEW private.day_pass_refund_review WITH (security_invoker=true) AS
  SELECT id FROM private.day_pass_early_review
  UNION
  SELECT t.id FROM private.play_pass_checks c JOIN private.finance_transactions t ON t.id=c.sale_id
  WHERE NOT t.excluded AND (c.result IN ('mismatch','denied','pending','unavailable')
    OR (c.checked_at IS NULL AND t.recorded_at<now()-interval '1 hour')
    OR (c.early AND c.result<>'refunded' AND NOT EXISTS (
      SELECT FROM private.finance_transactions f WHERE f.transaction_id=t.transaction_id
        AND f.kind='refund' AND NOT f.excluded AND f.environment=t.environment
        AND f.store=t.store AND f.product_id=t.product_id AND -f.amount=t.amount)));
REVOKE ALL ON private.day_pass_refund_review FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION private.run_play_pass_checks()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
  target text;
BEGIN
  IF NOT EXISTS (SELECT FROM private.play_pass_checks WHERE due_at<=now()) THEN RETURN; END IF;
  -- Explicit deployment switch. Do not infer the store from a project URL.
  -- The worker independently checks its RevenueCat environment.
  SELECT decrypted_secret INTO target FROM vault.decrypted_secrets
    WHERE name='silarah_play_environment';
  IF EXISTS (SELECT FROM private.play_pass_checks c JOIN private.finance_transactions t ON t.id=c.sale_id
    WHERE c.due_at<=now() AND NOT t.excluded AND t.environment=target) THEN
    PERFORM private.invoke_edge_worker('play-pass-refunds','play_pass_refunds');
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION private.run_play_pass_checks() FROM PUBLIC,anon,authenticated,service_role;
SELECT cron.schedule('play_pass_refunds_5m','*/5 * * * *','SELECT private.run_play_pass_checks()');
NOTIFY pgrst, 'reload schema';
