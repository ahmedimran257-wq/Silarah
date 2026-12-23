-- Only the reference price for the prepaid pass changes. Existing sales
-- retain their actual amounts, and the separate minute pack stays at ₹19.
DO $price$
BEGIN
  UPDATE private.finance_price_list SET list_price=15
    WHERE product_id='silarah_day_pass' AND kind='premium' AND list_price IN (19,15);
  IF NOT FOUND THEN RAISE EXCEPTION 'unexpected_day_pass_price'; END IF;
END;
$price$;
