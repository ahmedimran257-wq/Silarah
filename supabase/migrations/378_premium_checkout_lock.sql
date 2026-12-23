-- Single-flight store checkout across installations. A lease is never proof
-- of purchase. Only the existing verified webhook can grant access/minutes.
CREATE TABLE private.store_checkout_locks (
  user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  lane text NOT NULL CHECK (lane IN ('premium','pack')),
  product text NOT NULL,
  action text NOT NULL CHECK (action IN ('buy','switch','pack')),
  lease uuid NOT NULL DEFAULT gen_random_uuid(),
  phase text NOT NULL DEFAULT 'opening'
    CHECK (phase IN ('opening','pending','unknown','confirmed','scheduled')),
  started_at timestamptz NOT NULL,
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (user_id,lane)
);
ALTER TABLE private.store_checkout_locks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.store_checkout_locks FROM PUBLIC,anon,authenticated,service_role;

-- The lock covers the entire Google Play sheet. After it closes a pending
-- membership must not prevent legitimate top-ups on an existing plan, or
-- vice versa. A retry never releases another device's outstanding lease.
CREATE FUNCTION public.begin_store_checkout(p_account uuid,p_product text,p_action text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
  member uuid := private.assert_authenticated();
  lane_key text := CASE WHEN p_action='pack' THEN 'pack' ELSE 'premium' END;
  ticket uuid;
  paid boolean;
  current_plan text;
  ts timestamptz;
  held private.store_checkout_locks%ROWTYPE;
BEGIN
  IF member IS DISTINCT FROM p_account THEN RAISE EXCEPTION 'wrong_account' USING ERRCODE='42501'; END IF;
  IF p_product IS NULL OR p_action IS NULL OR p_action NOT IN ('buy','switch','pack')
    OR (p_action='pack' AND NOT EXISTS (SELECT FROM private.call_pack_products WHERE active AND product_id=p_product))
    OR (p_action<>'pack' AND p_product NOT IN ('silarah_monthly','silarah_three_month','silarah_day_pass'))
    OR (p_action='switch' AND p_product='silarah_day_pass')
    THEN RAISE EXCEPTION 'invalid_checkout' USING ERRCODE='22023'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(member::text,378));
  ts:=clock_timestamp();
  SELECT coalesce(subscription_status IN ('active','grace') AND
    (subscription_expires_at IS NULL OR subscription_expires_at>ts),false)
    INTO paid FROM public.users WHERE id=member;
  IF NOT FOUND THEN RAISE EXCEPTION 'member_required' USING ERRCODE='42501'; END IF;

  -- Release a completed order even when the app died before its callback.
  -- Never match by price. The purchase clock and exact product both matter.
  FOR held IN SELECT * FROM private.store_checkout_locks WHERE user_id=member FOR UPDATE LOOP
    IF held.expires_at<=ts OR (held.phase='scheduled' AND NOT paid) OR EXISTS (
      SELECT FROM private.finance_transactions f
      WHERE f.user_id=member AND f.store='PLAY_STORE' AND NOT f.excluded
        AND f.recorded_at>=held.started_at AND f.occurred_at>=held.started_at
        AND private.finance_base_product(f.product_id)=held.product
        AND ((held.lane='premium' AND f.kind IN ('subscription_new','subscription_renewal'))
          OR (held.lane='pack' AND f.kind='pack_sale' AND EXISTS (
            SELECT FROM private.call_ledger c WHERE c.kind='pack_purchase'
              AND c.transaction_id=f.transaction_id AND c.user_id=member AND c.product_id=held.product)))
    ) THEN
      DELETE FROM private.store_checkout_locks WHERE user_id=member AND lane=held.lane;
    ELSIF held.lane=lane_key OR held.phase='opening' THEN
      RETURN jsonb_build_object('status',held.phase);
    END IF;
  END LOOP;

  IF p_action='buy' AND public.has_active_premium(member) THEN
    RETURN jsonb_build_object('status','active');
  ELSIF p_action='pack' AND NOT public.has_active_premium(member) THEN
    RETURN jsonb_build_object('status','unavailable');
  ELSIF p_action='switch' THEN
    SELECT private.finance_base_product(e.product_id) INTO current_plan
      FROM public.subscription_events e WHERE e.user_id=member
      AND e.event_type IN ('INITIAL_PURCHASE','RENEWAL','REFUND_REVERSED')
      AND private.finance_base_product(e.product_id) IN ('silarah_monthly','silarah_three_month')
      ORDER BY e.event_timestamp_ms DESC NULLS LAST,e.id DESC LIMIT 1;
    IF NOT paid OR current_plan IS NULL OR current_plan=p_product THEN
      RETURN jsonb_build_object('status','unavailable');
    END IF;
  END IF;

  INSERT INTO private.store_checkout_locks(user_id,lane,product,action,started_at,expires_at)
    VALUES(member,lane_key,p_product,p_action,ts,ts+interval '15 minutes')
    RETURNING lease INTO ticket;
  RETURN jsonb_build_object('status','reserved','lease',ticket);
END;
$$;

CREATE FUNCTION public.finish_store_checkout(p_account uuid,p_lease uuid,p_outcome text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
  member uuid := private.assert_authenticated();
  ts timestamptz;
  held private.store_checkout_locks%ROWTYPE;
  deadline timestamptz;
BEGIN
  IF member IS DISTINCT FROM p_account THEN RAISE EXCEPTION 'wrong_account' USING ERRCODE='42501'; END IF;
  IF p_outcome IS NULL OR p_outcome NOT IN ('cancelled','pending','unknown','confirmed','scheduled')
    THEN RAISE EXCEPTION 'invalid_checkout_outcome' USING ERRCODE='22023'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(member::text,378));
  ts:=clock_timestamp();
  SELECT * INTO held FROM private.store_checkout_locks
    WHERE user_id=member AND lease=p_lease AND phase='opening' AND expires_at>ts FOR UPDATE;
  IF NOT FOUND THEN RETURN false; END IF;
  IF p_outcome='cancelled' THEN
    DELETE FROM private.store_checkout_locks WHERE user_id=member AND lease=p_lease;
    RETURN true;
  END IF;
  IF p_outcome='scheduled' THEN
    IF held.action<>'switch' OR held.product<>'silarah_monthly' THEN RETURN false; END IF;
    SELECT subscription_expires_at INTO deadline FROM public.users WHERE id=member;
  END IF;
  UPDATE private.store_checkout_locks SET phase=p_outcome,
    expires_at=CASE
      WHEN p_outcome='scheduled' THEN coalesce(deadline,ts+interval '72 hours')
      WHEN p_outcome='unknown' THEN ts+interval '15 minutes'
      ELSE ts+interval '72 hours' END
    WHERE user_id=member AND lease=p_lease;
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.begin_store_checkout(uuid,text,text), public.finish_store_checkout(uuid,uuid,text)
  FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.begin_store_checkout(uuid,text,text), public.finish_store_checkout(uuid,uuid,text)
  TO authenticated;
NOTIFY pgrst,'reload schema';
