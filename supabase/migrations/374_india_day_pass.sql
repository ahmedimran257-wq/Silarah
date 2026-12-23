-- A prepaid receipt is independent of recurring subscriptions and gifts.
-- Never touch their event clocks, grace periods, renewal flags or minute runs.
-- A non-renewing sale has no monthly recurring value.
INSERT INTO private.finance_price_list(product_id,kind,label,list_price,sort_order)
VALUES ('silarah_day_pass','premium','Premium · 24 hours',19,0);

CREATE TABLE private.day_pass_receipts (
  transaction_hash bytea PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  last_event_ms bigint NOT NULL,
  revoked boolean NOT NULL,
  CHECK (ends_at >= starts_at AND ends_at <= starts_at + interval '24 hours')
);
CREATE INDEX day_pass_for_user ON private.day_pass_receipts(user_id, ends_at DESC)
  WHERE NOT revoked;
ALTER TABLE private.day_pass_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.day_pass_receipts FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.day_pass_until(p_user uuid)
RETURNS timestamptz
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT max(r.ends_at) FROM private.day_pass_receipts r
  WHERE r.user_id = p_user AND NOT r.revoked
    AND r.starts_at <= now() AND r.ends_at > now();
$$;
REVOKE ALL ON FUNCTION private.day_pass_until(uuid) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.has_active_premium(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    private.day_pass_until(p_user_id) IS NOT NULL OR coalesce((
      SELECT u.subscription_status IN ('active', 'grace')
        AND (
          u.subscription_expires_at IS NULL
          OR u.subscription_expires_at > now()
        )
      FROM public.users u
      WHERE u.id = p_user_id
    ), false)
    OR EXISTS (
      SELECT 1
      FROM public.promotional_premium_grants grant_row
      WHERE grant_row.user_id = p_user_id
        AND grant_row.starts_at <= now()
        AND grant_row.expires_at > now()
    )
    OR EXISTS (
      SELECT 1
      FROM private.test_premium_grants test_grant
      WHERE test_grant.user_id = p_user_id
        AND test_grant.revoked_at IS NULL
        AND test_grant.starts_at <= now()
        AND test_grant.expires_at > now()
    );
$$;

CREATE OR REPLACE FUNCTION public.get_my_premium_entitlement()
RETURNS TABLE (
  is_active boolean,
  source text,
  expires_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user_id uuid := private.assert_authenticated();
  v_subscription_status text;
  v_subscription_expires_at timestamptz;
  v_day timestamptz := private.day_pass_until(v_user_id);
  v_paid_active boolean := false;
  v_referral_expires_at timestamptz;
  v_test_expires_at timestamptz;
BEGIN
  SELECT u.subscription_status, u.subscription_expires_at
  INTO v_subscription_status, v_subscription_expires_at
  FROM public.users u
  WHERE u.id = v_user_id;

  v_paid_active := v_subscription_status IN ('active', 'grace')
    AND (
      v_subscription_expires_at IS NULL
      OR v_subscription_expires_at > now()
    );

  SELECT max(grant_row.expires_at)
  INTO v_referral_expires_at
  FROM public.promotional_premium_grants grant_row
  WHERE grant_row.user_id = v_user_id
    AND grant_row.starts_at <= now()
    AND grant_row.expires_at > now();

  SELECT max(test_grant.expires_at)
  INTO v_test_expires_at
  FROM private.test_premium_grants test_grant
  WHERE test_grant.user_id = v_user_id
    AND test_grant.revoked_at IS NULL
    AND test_grant.starts_at <= now()
    AND test_grant.expires_at > now();

  is_active := v_day IS NOT NULL OR v_paid_active
    OR v_referral_expires_at IS NOT NULL
    OR v_test_expires_at IS NOT NULL;
  source := CASE
    WHEN v_paid_active AND v_referral_expires_at IS NOT NULL
      THEN 'paid_and_referral'
    WHEN v_paid_active THEN 'paid'
    WHEN v_referral_expires_at IS NOT NULL THEN 'referral'
    WHEN v_test_expires_at IS NOT NULL THEN 'test'
    WHEN v_day IS NOT NULL THEN 'day_pass'
    ELSE 'none'
  END;
  expires_at := CASE
    WHEN source = 'day_pass' THEN v_day
    WHEN v_paid_active AND v_subscription_expires_at IS NULL THEN NULL
    ELSE (
      SELECT max(candidate_expiry)
      FROM unnest(ARRAY[
        CASE WHEN v_paid_active THEN v_subscription_expires_at END,
        v_referral_expires_at,
        v_test_expires_at
      ]) candidate_expiry
    )
  END;

  RETURN NEXT;
END;
$$;

CREATE OR REPLACE FUNCTION private.current_premium_expiry(p_user_id uuid)
RETURNS timestamptz
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_paid_lifetime boolean := false;
  v_paid_expiry timestamptz;
  v_promo_expiry timestamptz;
  v_test_expiry timestamptz;
BEGIN
  SELECT
    u.subscription_status IN ('active', 'grace')
      AND u.subscription_expires_at IS NULL,
    CASE
      WHEN u.subscription_status IN ('active', 'grace')
        AND u.subscription_expires_at > now()
      THEN u.subscription_expires_at
      ELSE NULL
    END
  INTO v_paid_lifetime, v_paid_expiry
  FROM public.users u
  WHERE u.id = p_user_id;

  IF coalesce(v_paid_lifetime, false) THEN
    RETURN NULL;
  END IF;

  SELECT max(grant_row.expires_at)
  INTO v_promo_expiry
  FROM public.promotional_premium_grants grant_row
  WHERE grant_row.user_id = p_user_id
    AND grant_row.starts_at <= now()
    AND grant_row.expires_at > now();

  IF to_regclass('private.test_premium_grants') IS NOT NULL THEN
    SELECT max(test_grant.expires_at)
    INTO v_test_expiry
    FROM private.test_premium_grants test_grant
    WHERE test_grant.user_id = p_user_id
      AND test_grant.revoked_at IS NULL
      AND test_grant.starts_at <= now()
      AND test_grant.expires_at > now();
  END IF;

  RETURN greatest(private.day_pass_until(p_user_id), v_paid_expiry, v_promo_expiry, v_test_expiry);
END;
$$;

-- Use the same entitlement decision for outgoing messages and the paywall.
CREATE OR REPLACE FUNCTION private.assert_outgoing_chat_entitlement(p_user_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_gender text;
BEGIN
  SELECT lower(trim(u.gender::text)) INTO v_gender FROM public.users u WHERE u.id = p_user_id;
  IF v_gender IS NULL OR v_gender NOT IN ('male', 'female') THEN
    RAISE EXCEPTION 'profile_gender_required' USING ERRCODE = 'P0001';
  END IF;
  IF v_gender = 'male' AND NOT public.has_active_premium(p_user_id) THEN
    RAISE EXCEPTION 'subscription_required' USING ERRCODE = 'P0001';
  END IF;
END;
$$;

-- call_premium_covered_until counts ONLY sources carrying an allowance.
-- A pass may spend packs but cannot start, bridge or reset a 30-day run.
CREATE OR REPLACE FUNCTION private.call_premium_run_target(
  p_user uuid, p_wallet private.call_wallets, p_event text
)
RETURNS TABLE (anchor_at timestamptz, covered_until timestamptz,
               last_anchor_at timestamptz, last_ended_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_anchor timestamptz := p_wallet.included_anchor_at;
  v_until timestamptz := p_wallet.premium_covered_until;
  v_last_anchor timestamptz := p_wallet.last_run_anchor_at;
  v_last_end timestamptz := p_wallet.last_run_ended_at;
BEGIN
  -- Coverage ran out at a known moment: the run ended then.
  IF v_anchor IS NOT NULL AND v_until IS NOT NULL AND v_until <= now() THEN
    v_last_anchor := v_anchor;
    v_last_end := v_until;
    v_anchor := NULL;
    v_until := NULL;
  END IF;

  IF private.call_premium_covered_until(p_user) IS NULL THEN
    -- Withdrawn before its time by an event.
    IF v_anchor IS NOT NULL THEN
      v_last_anchor := v_anchor;
      v_last_end := now();
      v_anchor := NULL;
    END IF;
    v_until := NULL;
  ELSE
    IF v_anchor IS NULL THEN
      IF v_last_anchor IS NOT NULL AND p_event IS NOT NULL AND p_event <> 'INITIAL_PURCHASE' THEN
        -- The subscription carried on (renewal, recovered billing retry,
        -- plan change, un-cancellation): same run, same periods.
        v_anchor := v_last_anchor;
      ELSIF v_last_anchor IS NOT NULL AND EXISTS (
        -- 336: a grant that already covered the last run is in force again
        -- (staff undid a revoke): the same run carries on, like a recovered
        -- subscription, so an undo never hands out fresh included minutes.
        SELECT 1 FROM public.promotional_premium_grants g
        WHERE g.user_id = p_user AND g.starts_at <= v_last_anchor
          AND g.starts_at <= now() AND g.expires_at > now()
        UNION ALL
        SELECT 1 FROM private.test_premium_grants t
        WHERE t.user_id = p_user AND t.revoked_at IS NULL AND t.starts_at <= v_last_anchor
          AND t.starts_at <= now() AND t.expires_at > now()
      ) THEN
        v_anchor := v_last_anchor;
      ELSE
        -- A new run: when its coverage began (a grant's start), never
        -- before the last run ended.
        SELECT greatest(coalesce(v_last_end, '-infinity'::timestamptz),
                        least(now(), coalesce(min(s.starts_at), now())))
        INTO v_anchor
        FROM (
          SELECT g.starts_at FROM public.promotional_premium_grants g
          WHERE g.user_id = p_user AND g.starts_at <= now() AND g.expires_at > now()
          UNION ALL
          SELECT t.starts_at FROM private.test_premium_grants t
          WHERE t.user_id = p_user AND t.revoked_at IS NULL
            AND t.starts_at <= now() AND t.expires_at > now()
        ) s;
      END IF;
    END IF;
    v_until := private.call_premium_covered_until(p_user);
  END IF;
  RETURN QUERY SELECT v_anchor, v_until, v_last_anchor, v_last_end;
END;
$function$;

CREATE OR REPLACE FUNCTION private.call_wallet_state(p_user uuid, p_lock boolean DEFAULT false)
RETURNS TABLE (
  premium boolean,
  included_remaining integer,
  included_granted integer,
  period_start timestamptz,
  period_end timestamptz,
  pack_minutes integer,
  available_minutes integer,
  pack_refund_count integer
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
#variable_conflict use_column
DECLARE
  v_settings private.call_settings := private.call_settings_row();
  v_wallet private.call_wallets%ROWTYPE;
  v_premium boolean;
  v_period private.call_included_periods%ROWTYPE;
  v_start timestamptz;
  v_len interval := make_interval(days => v_settings.included_period_days);
  v_k bigint;
  v_included integer := 0;
BEGIN
  PERFORM private.call_sync_premium_run(p_user, NULL);
  INSERT INTO private.call_wallets(user_id) VALUES (p_user)
  ON CONFLICT (user_id) DO NOTHING;
  IF p_lock THEN
    SELECT * INTO v_wallet FROM private.call_wallets w WHERE w.user_id = p_user FOR UPDATE;
  ELSE
    SELECT * INTO v_wallet FROM private.call_wallets w WHERE w.user_id = p_user;
  END IF;
  v_premium := public.has_active_premium(p_user);

  IF v_premium AND v_wallet.included_anchor_at IS NOT NULL THEN
    v_k := floor(extract(epoch FROM (now() - v_wallet.included_anchor_at))
                 / extract(epoch FROM v_len))::bigint;
    v_start := v_wallet.included_anchor_at + v_len * v_k;
    INSERT INTO private.call_included_periods(
      user_id, period_start, period_end, granted_minutes
    ) VALUES (p_user, v_start, v_start + v_len, v_settings.included_minutes)
    ON CONFLICT (user_id, period_start) DO NOTHING;
    SELECT * INTO v_period FROM private.call_included_periods cp
    WHERE cp.user_id = p_user AND cp.period_start = v_start;
    v_included := CASE WHEN v_period.forfeited_at IS NOT NULL THEN 0
      ELSE greatest(v_period.granted_minutes - v_period.used_minutes, 0) END;
  END IF;

  RETURN QUERY SELECT
    v_premium,
    v_included,
    coalesce(v_period.granted_minutes, 0),
    v_period.period_start,
    v_period.period_end,
    v_wallet.pack_minutes,
    CASE WHEN NOT v_premium OR v_wallet.pack_minutes < 0 THEN 0
      ELSE v_included + v_wallet.pack_minutes END,
    v_wallet.pack_refund_count;
END;
$function$;

CREATE OR REPLACE FUNCTION private.call_wallet_terms(p_user uuid)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT jsonb_build_object(
    'premium_until', CASE WHEN w.premium_covered_until = 'infinity'::timestamptz THEN NULL
                          ELSE greatest(w.premium_covered_until, private.day_pass_until(p_user)) END,
    'will_renew', private.call_premium_renews(p_user),
    'consent_required', NOT private.call_consent_ok(p_user)
  )
  FROM (SELECT p_user AS id) me
  LEFT JOIN private.call_wallets w ON w.user_id = me.id;
$function$;

-- Store an early revocation as a tombstone. Late sales, duplicated purchases
-- and old refunds cannot extend access or overwrite a different transaction.
CREATE FUNCTION public.apply_day_pass(
  p_user uuid, p_transaction text, p_kind text, p_event_ms bigint,
  p_purchase_ms bigint, p_expiry_ms bigint
) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_key bytea := sha256(convert_to(p_transaction,'UTF8'));
  v_old private.day_pass_receipts%ROWTYPE;
  v_cancel boolean := p_kind IN ('REVOCATION','REFUND','EXPIRATION');
  v_start timestamptz := to_timestamp(p_purchase_ms / 1000.0);
  v_end timestamptz := to_timestamp(p_expiry_ms / 1000.0);
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'service_role_required' USING ERRCODE = '42501';
  END IF;
  IF p_user IS NULL OR nullif(trim(p_transaction),'') IS NULL OR length(p_transaction) > 512
     OR p_event_ms IS NULL OR p_event_ms <= 0 OR p_kind IS NULL OR
     p_kind NOT IN ('INITIAL_PURCHASE','RENEWAL','REVOCATION','REFUND','EXPIRATION','REFUND_REVERSED')
  THEN RAISE EXCEPTION 'invalid_day_pass'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_transaction, 374));
  SELECT * INTO v_old FROM private.day_pass_receipts WHERE transaction_hash = v_key FOR UPDATE;
  IF FOUND THEN
    IF v_old.user_id <> p_user THEN RAISE EXCEPTION 'day_pass_owner_mismatch'; END IF;
    IF v_old.last_event_ms > p_event_ms OR (v_old.last_event_ms = p_event_ms AND
       (v_old.revoked OR NOT v_cancel)) THEN RETURN 'stale'; END IF;
    IF p_kind IN ('INITIAL_PURCHASE','RENEWAL') THEN RETURN 'duplicate'; END IF;
    IF v_cancel THEN
      UPDATE private.day_pass_receipts SET revoked = true, last_event_ms = p_event_ms
      WHERE transaction_hash = v_key;
    ELSE
      IF v_start IS DISTINCT FROM v_old.starts_at OR v_end IS NULL OR v_end <= v_start
        OR v_end > v_start + interval '24 hours' THEN RAISE EXCEPTION 'invalid_day_pass_reversal'; END IF;
      UPDATE private.day_pass_receipts SET revoked = false, last_event_ms = p_event_ms,
        ends_at = least(ends_at, v_end) WHERE transaction_hash = v_key;
    END IF;
  ELSE
    IF v_start IS NULL OR p_purchase_ms <= 0 OR p_purchase_ms > p_event_ms + 60000
      OR (NOT v_cancel AND (v_end IS NULL OR v_end <= v_start OR v_end > v_start + interval '24 hours'))
    THEN RAISE EXCEPTION 'invalid_day_pass_period'; END IF;
    INSERT INTO private.day_pass_receipts VALUES (
      v_key, p_user, v_start, CASE WHEN v_cancel THEN v_start + interval '24 hours' ELSE v_end END,
      p_event_ms, v_cancel
    );
  END IF;
  PERFORM private.sync_incognito_entitlement(p_user);
  RETURN 'applied';
END;
$$;
REVOKE ALL ON FUNCTION public.apply_day_pass(uuid,text,text,bigint,bigint,bigint) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_day_pass(uuid,text,text,bigint,bigint,bigint) TO service_role;
