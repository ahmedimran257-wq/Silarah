-- Play can remove a refunded prepaid order via EXPIRATION / UNSUBSCRIBE
-- with a positive price. A normal expiration has the same values. Only flag
-- shortened orders for reconciliation. Never infer a negative payment.
ALTER TABLE private.day_pass_receipts ADD COLUMN ended_early boolean NOT NULL DEFAULT false;

-- Preserve the original deadline and the earliest evidence of a shortened
-- period, including delayed webhooks that arrive after the original end.
DO $patch$
DECLARE
  original text := pg_get_functiondef('public.apply_day_pass(uuid,text,text,bigint,bigint,bigint)'::regprocedure);
  cancel_sql text := 'SET revoked = true, last_event_ms = p_event_ms';
  reverse_sql text := 'SET revoked = false, last_event_ms = p_event_ms';
BEGIN
  IF cardinality(string_to_array(original,cancel_sql)) <> 2
     OR cardinality(string_to_array(original,reverse_sql)) <> 2 THEN
    RAISE EXCEPTION 'Unexpected day pass routine';
  END IF;
  original := replace(original,cancel_sql,cancel_sql || $sql$,
        ended_early = ended_early OR
          (v_end IS NOT NULL AND v_end >= starts_at AND v_end < ends_at - interval '1 second')
          OR to_timestamp(p_event_ms / 1000.0) < ends_at - interval '1 second'$sql$);
  EXECUTE replace(original,reverse_sql,reverse_sql || ', ended_early = false');
END;
$patch$;

-- A receipt may have been revoked before the new flag existed. Check the
-- original event clock too. Ignore tiny clock differences on normal expiry.
CREATE VIEW private.day_pass_refund_review WITH (security_invoker=true) AS
  SELECT t.id
  FROM private.finance_transactions t
  JOIN private.day_pass_receipts r
    ON r.transaction_hash = sha256(convert_to(t.transaction_id,'UTF8'))
   AND r.user_id = t.user_id
  WHERE t.kind IN ('subscription_new','subscription_renewal')
    AND t.store = 'PLAY_STORE' AND t.product_id = 'silarah_day_pass:day-pass'
    AND NOT t.excluded AND r.revoked
    AND (r.ended_early OR to_timestamp(r.last_event_ms / 1000.0) < r.ends_at - interval '1 second')
    AND NOT EXISTS (
      SELECT 1 FROM private.finance_transactions f
      WHERE f.kind = 'refund' AND NOT f.excluded AND f.store = t.store
        AND f.transaction_id = t.transaction_id AND f.product_id = t.product_id
        AND f.environment IS NOT DISTINCT FROM t.environment
    );
REVOKE ALL ON private.day_pass_refund_review FROM PUBLIC, anon, authenticated, service_role;

-- Keep the existing owner, MFA, date range, sandbox and pagination checks.
DO $patch$
DECLARE
  item record;
  original text;
BEGIN
  FOR item IN SELECT * FROM (VALUES
    ('admin_finance_overview(date,date,boolean)', $old$'data_quality', jsonb_build_object($old$,
      $new$'data_quality', jsonb_build_object(
        'pass_review', (SELECT count(*) FROM rng JOIN private.day_pass_refund_review USING(id)),$new$),
    ('admin_finance_transactions(date,date,text,text,boolean,integer,integer)',
      $old$WHEN 'premium' THEN t.product_kind = 'premium'$old$,
      $new$WHEN 'pass_review' THEN t.id IN (SELECT id FROM private.day_pass_refund_review)
            WHEN 'premium' THEN t.product_kind = 'premium'$new$),
    ('admin_finance_transactions(date,date,text,text,boolean,integer,integer)',
      $old$'product_id', f.product_id, 'label', coalesce(pl.label, f.product_id),$old$,
      $new$'product_id', f.product_id, 'label', coalesce(pl.label, f.product_id),
          'pass_review', f.id IN (SELECT id FROM private.day_pass_refund_review),$new$)
  ) AS changes(signature, needle, replacement)
  LOOP
    original := pg_get_functiondef(('public.'||item.signature)::regprocedure);
    IF cardinality(string_to_array(original,item.needle)) <> 2
      OR strpos(original,'private.finance_assert_owner()') = 0 THEN
      RAISE EXCEPTION 'Unexpected definition of %',item.signature;
    END IF;
    EXECUTE replace(original,item.needle,item.replacement);
  END LOOP;
END;
$patch$;
NOTIFY pgrst, 'reload schema';
