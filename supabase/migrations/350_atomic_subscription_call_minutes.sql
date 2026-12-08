-- Keep the entitlement and its included-minute adjustment in one transaction.
-- Store a fingerprint of the individual store transaction, never a purchase token.
ALTER TABLE public.subscription_events
  ADD COLUMN call_purchase_key text,
  ADD COLUMN store_purchased_at timestamptz;
ALTER TABLE private.call_included_periods ADD COLUMN forfeited_purchase_key text;

CREATE FUNCTION public.apply_revenuecat_subscription_and_minutes(
  p_user_id uuid, p_provider_event_id text, p_event_type text, p_event_timestamp_ms bigint,
  p_subscription_status text, p_subscription_expires_at timestamptz, p_product_id text,
  p_currency text, p_price numeric, p_event_expires_at timestamptz, p_replaced_product_id text,
  p_transaction_id text, p_purchased_at_ms bigint
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_result jsonb;
  v_paid_at timestamptz := to_timestamp(p_purchased_at_ms / 1000.0);
  v_event_at timestamptz := to_timestamp(p_event_timestamp_ms / 1000.0);
  v_product text := split_part(p_product_id, ':', 1);
  v_key text := encode(sha256(convert_to(nullif(p_transaction_id, ''), 'UTF8')), 'hex');
  v_sale record;
  v_target timestamptz;
  v_delta integer;
  v_legacy_retry boolean := false;
  v_is_adjustment boolean := p_event_type IN ('REFUND', 'REVOCATION', 'REFUND_REVERSED');
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'service_role_required' USING ERRCODE = '42501';
  END IF;
  -- Same lock and ordering as the entitlement RPC; redeliveries serialize here.
  PERFORM 1 FROM public.users WHERE id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('applied', false, 'reason', 'user_not_found');
  END IF;

  IF v_is_adjustment THEN
    -- Legacy purchases can be identified from the existing finance ledger.
    -- Historical imports may lack store IDs. Accept an exact purchase instant;
    -- a later notification could be for a different renewal.
    SELECT e.id, e.expires_at, e.event_timestamp_ms, e.created_at
    INTO v_sale
    FROM public.subscription_events e
    LEFT JOIN private.finance_transactions f ON f.provider_event_id = e.provider_event_id
    WHERE e.user_id = p_user_id AND e.event_type IN ('INITIAL_PURCHASE','RENEWAL')
      AND split_part(e.product_id, ':', 1) = v_product
      AND (e.call_purchase_key = v_key OR (v_key IS NOT NULL AND f.transaction_id = p_transaction_id)
        OR ((v_key IS NULL OR (e.call_purchase_key IS NULL AND f.transaction_id IS NULL))
          AND (e.store_purchased_at = v_paid_at OR
            (e.store_purchased_at IS NULL AND (e.event_timestamp_ms = p_purchased_at_ms
              OR (f.source = 'revenuecat' AND f.occurred_at = v_paid_at))))))
    ORDER BY (e.call_purchase_key = v_key OR f.transaction_id = p_transaction_id) DESC NULLS LAST,
             e.event_timestamp_ms ASC
    LIMIT 1;

    IF v_sale.id IS NULL THEN
      -- A refund can arrive before its purchase. Roll back and let RevenueCat
      -- redeliver it; never debit an unrelated Premium period.
      RAISE EXCEPTION 'subscription_purchase_not_identified';
    END IF;
    v_key := v_sale.id::text;

    IF EXISTS (SELECT 1 FROM public.subscription_events e WHERE e.user_id = p_user_id
        AND e.event_type IN ('INITIAL_PURCHASE','RENEWAL')
        AND split_part(e.product_id, ':', 1) = v_product
        AND e.event_timestamp_ms > v_sale.event_timestamp_ms) THEN
      RETURN jsonb_build_object('applied', false, 'reason', 'historical_purchase');
    END IF;

    IF p_event_type <> 'REFUND_REVERSED' AND NOT EXISTS (
      SELECT 1 FROM public.subscription_events e WHERE e.user_id = p_user_id
        AND e.event_type IN ('INITIAL_PURCHASE','RENEWAL')
        AND e.event_timestamp_ms > v_sale.event_timestamp_ms
    ) THEN
      -- Materialize the wallet period before a refund can end the Premium run.
      -- A delayed delivery cannot touch a window that began after the event.
      SELECT s.period_start INTO v_target FROM private.call_wallet_state(p_user_id, true) s
      JOIN private.call_wallets w ON w.user_id = p_user_id
      WHERE s.period_start IS NOT NULL AND v_event_at < s.period_end
        AND w.included_anchor_at <= greatest(v_sale.created_at, v_paid_at)
        AND v_sale.expires_at > s.period_start
        AND (v_event_at >= s.period_start OR (w.included_anchor_at = s.period_start
          AND v_event_at >= to_timestamp(v_sale.event_timestamp_ms / 1000.0)));
      -- A delivery interrupted by the previous webhook may already have
      -- ended the run. Only its original period can still be reconciled.
      IF v_target IS NULL THEN
        SELECT cp.period_start INTO v_target FROM private.call_wallets w
        JOIN private.call_included_periods cp ON cp.user_id = w.user_id
        WHERE w.user_id = p_user_id AND w.included_anchor_at IS NULL
          AND w.last_run_anchor_at <= greatest(v_sale.created_at, v_paid_at)
          AND cp.period_start >= w.last_run_anchor_at AND cp.period_end > v_event_at
          AND cp.period_start < v_sale.expires_at
          AND (cp.period_start <= v_event_at OR cp.period_start = w.last_run_anchor_at)
        ORDER BY cp.period_start DESC LIMIT 1;
      END IF;
    END IF;
  END IF;

  v_result := public.apply_revenuecat_subscription_event(p_user_id, p_provider_event_id,
    p_event_type, p_event_timestamp_ms, p_subscription_status, p_subscription_expires_at,
    p_product_id, p_currency, p_price, p_event_expires_at, p_replaced_product_id);

  IF p_event_type IN ('INITIAL_PURCHASE','RENEWAL') THEN
    UPDATE public.subscription_events SET call_purchase_key = coalesce(call_purchase_key, v_key),
        store_purchased_at = coalesce(store_purchased_at, v_paid_at)
    WHERE user_id = p_user_id AND provider_event_id = p_provider_event_id
      AND (call_purchase_key IS NULL OR store_purchased_at IS NULL);
  END IF;
  IF v_is_adjustment AND v_result->>'reason' = 'duplicate_event' THEN
    SELECT EXISTS (SELECT 1 FROM public.subscription_events e
      JOIN public.users u ON u.id = e.user_id
      WHERE e.user_id = p_user_id AND e.provider_event_id = p_provider_event_id
        AND e.event_type = p_event_type AND e.call_purchase_key IS NULL
        AND e.event_timestamp_ms = u.last_billing_event_ts
        AND NOT EXISTS (SELECT 1 FROM public.subscription_events other
          WHERE other.user_id = e.user_id AND other.id <> e.id
            AND other.event_timestamp_ms = e.event_timestamp_ms)
        AND NOT EXISTS (SELECT 1 FROM private.call_ledger l
          WHERE l.provider_event_id = p_provider_event_id || ':included')) INTO v_legacy_retry;
  END IF;
  IF NOT v_is_adjustment THEN
    RETURN v_result;
  END IF;
  -- Also mark a new stale event, so its duplicate cannot look like a
  -- pre-migration refund interrupted after the entitlement write.
  IF v_result->>'reason' = 'stale_event' THEN
    UPDATE public.subscription_events SET call_purchase_key = v_key
    WHERE user_id = p_user_id AND provider_event_id = p_provider_event_id;
  END IF;
  IF (v_result->>'applied')::boolean IS NOT TRUE AND NOT v_legacy_retry THEN
    RETURN v_result;
  END IF;
  UPDATE public.subscription_events SET call_purchase_key = v_key
  WHERE user_id = p_user_id AND provider_event_id = p_provider_event_id;

  IF p_event_type = 'REFUND_REVERSED' THEN
    WITH restored AS (
      UPDATE private.call_included_periods cp SET forfeited_at = NULL, forfeited_purchase_key = NULL
      WHERE cp.user_id = p_user_id AND cp.period_end > now() AND (
        cp.forfeited_purchase_key = v_key OR (cp.forfeited_purchase_key IS NULL AND EXISTS (
          -- Before migration 350, the ledger and forfeiture shared the same
          -- transaction timestamp. Link its refund to the exact store transaction.
          SELECT 1 FROM private.finance_transactions f
          JOIN private.call_ledger l ON l.provider_event_id = f.provider_event_id || ':included'
          WHERE f.user_id = p_user_id AND f.kind = 'refund' AND f.transaction_id = p_transaction_id
            AND l.user_id = cp.user_id AND l.note = 'premium_refunded' AND l.created_at = cp.forfeited_at
        )))
      RETURNING greatest(granted_minutes - used_minutes, 0) AS minutes
    ) SELECT sum(minutes) INTO v_delta FROM restored;
  ELSE
    UPDATE private.call_included_periods SET forfeited_at = now(), forfeited_purchase_key = v_key
    WHERE user_id = p_user_id AND period_start = v_target AND forfeited_at IS NULL
    RETURNING -greatest(granted_minutes - used_minutes, 0) INTO v_delta;
  END IF;
  IF v_delta IS NOT NULL THEN
    INSERT INTO private.call_ledger(user_id, kind, included_minutes_delta, provider_event_id, note)
    VALUES (p_user_id, 'included_forfeit', v_delta, p_provider_event_id || ':included',
      CASE WHEN p_event_type = 'REFUND_REVERSED' THEN 'premium_refund_reversed' ELSE 'premium_refunded' END);
  END IF;
  RETURN v_result;
END;
$function$;
REVOKE ALL ON FUNCTION public.apply_revenuecat_subscription_and_minutes(uuid,text,text,bigint,text,
  timestamptz,text,text,numeric,timestamptz,text,text,bigint) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_revenuecat_subscription_and_minutes(uuid,text,text,bigint,text,
  timestamptz,text,text,numeric,timestamptz,text,text,bigint) TO service_role;
NOTIFY pgrst, 'reload schema';
