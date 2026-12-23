-- A Play account may sync to another installation before the buyer's
-- callback. Keep authenticated checkout evidence independent of the sheet
-- lock, which can disappear on a timeout or an SDK receipt conflict.
CREATE TABLE private.day_pass_checkouts (
  lease uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  buyer_hash text NOT NULL,
  started_at timestamptz NOT NULL,
  transaction_hash bytea UNIQUE
);
CREATE INDEX day_pass_checkouts_buyer_idx ON private.day_pass_checkouts(buyer_hash, started_at DESC);
CREATE INDEX day_pass_checkouts_age_idx ON private.day_pass_checkouts(started_at);
ALTER TABLE private.day_pass_checkouts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.day_pass_checkouts FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION private.capture_day_pass_checkout() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  DELETE FROM private.day_pass_checkouts WHERE started_at < now() - interval '7 days';
  INSERT INTO private.day_pass_checkouts(lease,user_id,buyer_hash,started_at)
    VALUES(NEW.lease,NEW.user_id,encode(sha256(convert_to(NEW.user_id::text,'UTF8')),'base64'),NEW.started_at);
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.capture_day_pass_checkout() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER capture_day_pass_checkout AFTER INSERT ON private.store_checkout_locks
  FOR EACH ROW WHEN (NEW.lane='premium' AND NEW.action='buy' AND NEW.product='silarah_day_pass')
  EXECUTE FUNCTION private.capture_day_pass_checkout();

-- The Edge function supplies only the identifier read directly from Play.
-- Never accept the webhook's app user ID, aliases or a client-selected owner.
-- A bound order stays with its original member, including late refunds.
CREATE FUNCTION public.apply_verified_day_pass(
  p_transaction text, p_kind text, p_event_ms bigint, p_purchase_ms bigint,
  p_expiry_ms bigint, p_buyer_hash text, p_order_ms bigint
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
  k bytea := sha256(convert_to(p_transaction,'UTF8'));
  buyer uuid;
  ticket uuid;
  ordered_at timestamptz := to_timestamp(p_order_ms / 1000.0);
  result text;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'service_role_required' USING ERRCODE='42501';
  END IF;
  IF p_transaction IS NULL OR p_transaction !~ '^GPA[.][0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{5}([.][.][0-9]+)?$'
    THEN RAISE EXCEPTION 'invalid_play_order'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_transaction,374));
  SELECT user_id INTO buyer FROM private.day_pass_receipts WHERE transaction_hash=k FOR UPDATE;
  IF FOUND THEN
    IF p_buyer_hash IS NOT NULL AND p_buyer_hash <> encode(sha256(convert_to(buyer::text,'UTF8')),'base64')
      THEN RAISE EXCEPTION 'day_pass_owner_mismatch'; END IF;
  ELSE
    IF p_buyer_hash IS NULL THEN RETURN jsonb_build_object('status','verify'); END IF;
    IF ordered_at IS NULL OR ordered_at > clock_timestamp()+interval '1 minute'
       OR p_purchase_ms IS NULL OR p_purchase_ms < p_order_ms-60000 OR p_purchase_ms > p_order_ms+259200000
      THEN RAISE EXCEPTION 'invalid_play_order_clock'; END IF;
    -- The Play order is created during the sheet, even if its payment
    -- settles later. Neither a later restore nor a second order reuses it.
    SELECT lease,user_id INTO ticket,buyer FROM private.day_pass_checkouts
      WHERE buyer_hash=p_buyer_hash AND transaction_hash IS NULL
        AND started_at BETWEEN ordered_at-interval '15 minutes' AND ordered_at+interval '2 seconds'
      ORDER BY started_at DESC LIMIT 1 FOR UPDATE;
    IF NOT FOUND THEN RETURN jsonb_build_object('status','unmatched'); END IF;
    UPDATE private.day_pass_checkouts SET transaction_hash=k WHERE lease=ticket;
  END IF;
  result:=public.apply_day_pass(buyer,p_transaction,p_kind,p_event_ms,p_purchase_ms,p_expiry_ms);
  RETURN jsonb_build_object('status',result,'owner',buyer);
END;
$$;
REVOKE ALL ON FUNCTION public.apply_day_pass(uuid,text,text,bigint,bigint,bigint) FROM service_role;
REVOKE ALL ON FUNCTION public.apply_verified_day_pass(text,text,bigint,bigint,bigint,text,bigint)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.apply_verified_day_pass(text,text,bigint,bigint,bigint,text,bigint) TO service_role;
