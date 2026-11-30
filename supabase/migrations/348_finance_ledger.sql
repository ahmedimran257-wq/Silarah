-- Money ledger for the admin "Money" page (30 Nov 2026).
--
-- Silarah's bookkeeping, kept next to the data it comes from:
--   * finance_transactions: every payment and refund the store reports through
--     RevenueCat (Premium purchases and renewals, call packs, refunds and
--     reversed refunds) with the store's own tax and commission estimates.
--     Written only by the revenuecat-webhook function, once per event.
--   * finance_expenses: running costs the owner records (Stream, Supabase,
--     domain, accountant ...), with GST paid on them.
--   * finance_payouts: money Google actually paid into the bank, so expected
--     and received amounts can be reconciled month by month.
--   * finance_settings: GST registration, rate and threshold, store fee and
--     the Indian financial year (April to March).
-- Earlier purchases are imported from subscription_events and the call
-- ledger; amounts an older webhook stored in US dollars are replaced by the
-- list price and marked as estimates.
--
-- Super admins only. Every change is written to the audit log. Records stay
-- when a member deletes their account (user_id becomes NULL), because
-- payment records must be kept for tax purposes.

-- ---------------------------------------------------------------------------
-- 1. Tables
-- ---------------------------------------------------------------------------

CREATE TABLE private.finance_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  gst_registered boolean NOT NULL DEFAULT false,
  gst_registered_from date,
  gstin text CHECK (gstin IS NULL OR gstin ~ '^[0-9]{2}[A-Z0-9]{13}$'),
  gst_rate numeric(5,2) NOT NULL DEFAULT 18 CHECK (gst_rate >= 0 AND gst_rate <= 40),
  gst_threshold_inr numeric(14,2) NOT NULL DEFAULT 2000000 CHECK (gst_threshold_inr > 0),
  gst_warning_inr numeric(14,2) NOT NULL DEFAULT 1500000 CHECK (gst_warning_inr > 0),
  store_fee_percent numeric(5,2) NOT NULL DEFAULT 15 CHECK (store_fee_percent >= 0 AND store_fee_percent <= 50),
  fy_start_month smallint NOT NULL DEFAULT 4 CHECK (fy_start_month BETWEEN 1 AND 12),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  CHECK (NOT gst_registered OR gst_registered_from IS NOT NULL)
);
INSERT INTO private.finance_settings DEFAULT VALUES;

-- Product names and list prices (India). Used to label rows and to estimate
-- amounts that were never recorded with a price.
CREATE TABLE private.finance_price_list (
  product_id text PRIMARY KEY,
  kind text NOT NULL CHECK (kind IN ('premium', 'call_pack')),
  label text NOT NULL,
  currency text NOT NULL DEFAULT 'INR',
  list_price numeric(12,2) NOT NULL CHECK (list_price > 0),
  months smallint,
  minutes integer,
  sort_order smallint NOT NULL DEFAULT 0
);
INSERT INTO private.finance_price_list(product_id, kind, label, list_price, months, minutes, sort_order) VALUES
  ('silarah_monthly', 'premium', 'Premium · monthly', 299, 1, NULL, 1),
  ('silarah_three_month', 'premium', 'Premium · 3 months', 749, 3, NULL, 2),
  ('silarah_calls_20', 'call_pack', 'Call pack · 20 min', 19, NULL, 20, 3),
  ('silarah_calls_60', 'call_pack', 'Call pack · 60 min', 49, NULL, 60, 4),
  ('silarah_calls_150', 'call_pack', 'Call pack · 150 min', 99, NULL, 150, 5),
  ('silarah_calls_350', 'call_pack', 'Call pack · 350 min', 199, NULL, 350, 6);

CREATE TABLE private.finance_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  provider_event_id text NOT NULL UNIQUE,
  source text NOT NULL DEFAULT 'revenuecat' CHECK (source IN ('revenuecat', 'history_import')),
  occurred_at timestamptz NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT now(),
  user_id uuid REFERENCES public.users(id) ON DELETE SET NULL,
  app_user_id text,
  kind text NOT NULL CHECK (kind IN (
    'subscription_new', 'subscription_renewal', 'pack_sale', 'refund', 'refund_reversed'
  )),
  product_kind text NOT NULL CHECK (product_kind IN ('premium', 'call_pack', 'other')),
  product_id text,
  event_type text NOT NULL,
  store text,
  environment text,
  country_code text,
  currency text NOT NULL,
  amount numeric(14,2) NOT NULL,
  amount_usd numeric(14,4),
  store_tax_rate numeric(7,6) CHECK (store_tax_rate IS NULL OR (store_tax_rate >= 0 AND store_tax_rate < 1)),
  store_commission_rate numeric(7,6) CHECK (store_commission_rate IS NULL OR (store_commission_rate >= 0 AND store_commission_rate < 1)),
  period_type text,
  renewal_number integer,
  offer_code text,
  transaction_id text,
  original_transaction_id text,
  is_estimated boolean NOT NULL DEFAULT false,
  estimate_note text,
  excluded boolean NOT NULL DEFAULT false,
  excluded_reason text,
  excluded_by uuid,
  excluded_at timestamptz,
  CHECK ((kind = 'refund') = (amount < 0)),
  CHECK (NOT excluded OR excluded_reason IS NOT NULL)
);
CREATE INDEX finance_transactions_occurred_idx ON private.finance_transactions (occurred_at DESC);
CREATE INDEX finance_transactions_user_idx ON private.finance_transactions (user_id, occurred_at DESC);

CREATE TABLE private.finance_expenses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  spent_on date NOT NULL,
  vendor text NOT NULL CHECK (length(vendor) BETWEEN 2 AND 120),
  category text NOT NULL CHECK (category IN (
    'hosting_database', 'calling', 'email_messaging', 'payments_billing', 'domain_website',
    'store_developer', 'software_tools', 'marketing', 'legal_accounting', 'devices_hardware',
    'bank_charges', 'taxes_government', 'people_contractors', 'other'
  )),
  description text CHECK (description IS NULL OR length(description) <= 500),
  currency text NOT NULL DEFAULT 'INR' CHECK (currency ~ '^[A-Z]{3}$'),
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  amount_inr numeric(14,2) NOT NULL CHECK (amount_inr > 0),
  gst_paid_inr numeric(14,2) NOT NULL DEFAULT 0 CHECK (gst_paid_inr >= 0),
  invoice_ref text CHECK (invoice_ref IS NULL OR length(invoice_ref) <= 120),
  payment_method text NOT NULL DEFAULT 'card' CHECK (payment_method IN ('card', 'upi', 'bank_transfer', 'cash', 'store_deduction', 'other')),
  recurring text NOT NULL DEFAULT 'none' CHECK (recurring IN ('none', 'monthly', 'yearly')),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz,
  deleted_by uuid,
  deleted_reason text,
  CHECK (gst_paid_inr <= amount_inr)
);
CREATE INDEX finance_expenses_spent_idx ON private.finance_expenses (spent_on DESC) WHERE deleted_at IS NULL;

CREATE TABLE private.finance_payouts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  received_on date NOT NULL,
  source text NOT NULL DEFAULT 'google_play' CHECK (source IN ('google_play', 'other')),
  period_month date NOT NULL CHECK (period_month = date_trunc('month', period_month)::date),
  amount_inr numeric(14,2) NOT NULL CHECK (amount_inr <> 0),
  reference text CHECK (reference IS NULL OR length(reference) <= 120),
  note text CHECK (note IS NULL OR length(note) <= 500),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz,
  deleted_by uuid,
  deleted_reason text
);
CREATE INDEX finance_payouts_period_idx ON private.finance_payouts (period_month DESC) WHERE deleted_at IS NULL;

ALTER TABLE private.finance_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.finance_price_list ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.finance_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.finance_expenses ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.finance_payouts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.finance_settings, private.finance_price_list, private.finance_transactions,
  private.finance_expenses, private.finance_payouts FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Helpers
-- ---------------------------------------------------------------------------

-- "silarah_monthly:monthly" (Play subscription:base plan) -> "silarah_monthly".
CREATE FUNCTION private.finance_base_product(p_product_id text)
RETURNS text
LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT nullif(split_part(coalesce(p_product_id, ''), ':', 1), '');
$function$;

CREATE FUNCTION private.finance_product_kind(p_product_id text)
RETURNS text
LANGUAGE sql STABLE SET search_path TO ''
AS $function$
  SELECT coalesce(
    (SELECT pl.kind FROM private.finance_price_list pl
      WHERE pl.product_id = private.finance_base_product(p_product_id)),
    CASE
      WHEN private.finance_base_product(p_product_id) LIKE 'silarah\_calls\_%' THEN 'call_pack'
      WHEN private.finance_base_product(p_product_id) LIKE 'silarah\_%' THEN 'premium'
      ELSE 'other'
    END
  );
$function$;

-- RevenueCat sends rates as fractions (0.15); accept percentages too.
CREATE FUNCTION private.finance_rate(p_value text)
RETURNS numeric
LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
DECLARE v numeric;
BEGIN
  IF p_value IS NULL OR p_value !~ '^-?[0-9]+(\.[0-9]+)?$' THEN RETURN NULL; END IF;
  v := p_value::numeric;
  IF v > 1 THEN v := v / 100; END IF;
  IF v < 0 OR v >= 1 THEN RETURN NULL; END IF;
  RETURN round(v, 6);
END;
$function$;

-- What the store is expected to pay out for one row: the price less the
-- store's tax and commission estimates, or less the default store fee.
CREATE FUNCTION private.finance_expected_proceeds(
  p_amount numeric, p_tax_rate numeric, p_commission_rate numeric, p_default_fee_percent numeric
)
RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN p_commission_rate IS NOT NULL
      THEN p_amount * (1 - coalesce(p_tax_rate, 0)) * (1 - p_commission_rate)
    ELSE p_amount * (1 - p_default_fee_percent / 100)
  END;
$function$;

-- Start of the financial year that contains p_day.
CREATE FUNCTION private.finance_fy_start(p_day date, p_start_month smallint)
RETURNS date
LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT make_date(
    extract(year FROM p_day)::int - CASE WHEN extract(month FROM p_day)::int < p_start_month THEN 1 ELSE 0 END,
    p_start_month, 1);
$function$;

CREATE FUNCTION private.finance_ist_start(p_day date)
RETURNS timestamptz
LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT p_day::timestamp AT TIME ZONE 'Asia/Kolkata';
$function$;

REVOKE ALL ON FUNCTION private.finance_base_product(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.finance_product_kind(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.finance_rate(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.finance_expected_proceeds(numeric, numeric, numeric, numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.finance_fy_start(date, smallint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.finance_ist_start(date) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Recording store events (revenuecat-webhook, service role only)
-- ---------------------------------------------------------------------------

-- Takes the RevenueCat event as received. Records only events that move
-- money; everything else returns recorded = false. Idempotent per event id.
CREATE FUNCTION public.finance_record_store_event(p_event jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_type text := p_event->>'type';
  v_event_id text := p_event->>'id';
  v_amount numeric;
  v_kind text;
  v_product text := coalesce(p_event->>'product_id', p_event->>'new_product_id');
  v_app_user text := p_event->>'app_user_id';
  v_user uuid;
  v_at timestamptz;
  v_id uuid;
BEGIN
  IF v_event_id IS NULL OR v_type IS NULL THEN
    RAISE EXCEPTION 'invalid_event' USING ERRCODE = '22023';
  END IF;
  -- Only these types can carry a charge or a refund. PRODUCT_CHANGE is a
  -- note: the new plan's own purchase or renewal event carries the charge.
  IF v_type NOT IN ('INITIAL_PURCHASE', 'RENEWAL', 'NON_RENEWING_PURCHASE', 'CANCELLATION', 'REFUND_REVERSED') THEN
    RETURN jsonb_build_object('recorded', false, 'reason', 'no_money_movement');
  END IF;
  BEGIN
    v_amount := coalesce((p_event->>'price_in_purchased_currency')::numeric, (p_event->>'price')::numeric);
  EXCEPTION WHEN invalid_text_representation THEN
    v_amount := NULL;
  END;
  IF v_amount IS NULL OR v_amount = 0 THEN
    RETURN jsonb_build_object('recorded', false, 'reason', 'no_amount');
  END IF;

  v_kind := CASE
    WHEN v_type = 'REFUND_REVERSED' THEN 'refund_reversed'
    WHEN v_amount < 0 THEN 'refund'
    WHEN v_type = 'INITIAL_PURCHASE' THEN 'subscription_new'
    WHEN v_type = 'RENEWAL' THEN 'subscription_renewal'
    WHEN v_type = 'NON_RENEWING_PURCHASE' THEN 'pack_sale'
    ELSE NULL
  END;
  IF v_kind IS NULL THEN
    -- A cancellation without a negative price is not a refund.
    RETURN jsonb_build_object('recorded', false, 'reason', 'no_money_movement');
  END IF;
  IF v_kind = 'refund_reversed' THEN v_amount := abs(v_amount); END IF;

  IF v_app_user ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    SELECT u.id INTO v_user FROM public.users u WHERE u.id = v_app_user::uuid;
  END IF;

  v_at := CASE WHEN (p_event->>'purchased_at_ms') ~ '^[0-9]{10,}$' AND v_kind IN ('subscription_new', 'subscription_renewal', 'pack_sale')
               THEN to_timestamp((p_event->>'purchased_at_ms')::bigint / 1000.0)
               WHEN (p_event->>'event_timestamp_ms') ~ '^[0-9]{10,}$'
               THEN to_timestamp((p_event->>'event_timestamp_ms')::bigint / 1000.0)
               ELSE now() END;

  INSERT INTO private.finance_transactions(
    provider_event_id, source, occurred_at, user_id, app_user_id, kind, product_kind, product_id,
    event_type, store, environment, country_code, currency, amount, amount_usd,
    store_tax_rate, store_commission_rate, period_type, renewal_number, offer_code,
    transaction_id, original_transaction_id
  ) VALUES (
    v_event_id, 'revenuecat', v_at, v_user, v_app_user, v_kind, private.finance_product_kind(v_product), v_product,
    v_type, p_event->>'store', p_event->>'environment', upper(nullif(p_event->>'country_code', '')),
    coalesce(upper(nullif(p_event->>'currency', '')), 'UNKNOWN'), round(v_amount, 2),
    CASE WHEN (p_event->>'price') ~ '^-?[0-9]+(\.[0-9]+)?$'
         THEN CASE WHEN v_kind = 'refund_reversed' THEN abs((p_event->>'price')::numeric) ELSE (p_event->>'price')::numeric END END,
    private.finance_rate(p_event->>'tax_percentage'), private.finance_rate(p_event->>'commission_percentage'),
    p_event->>'period_type',
    CASE WHEN (p_event->>'renewal_number') ~ '^[0-9]+$' THEN (p_event->>'renewal_number')::int END,
    nullif(p_event->>'offer_code', ''),
    p_event->>'transaction_id', p_event->>'original_transaction_id'
  )
  ON CONFLICT (provider_event_id) DO NOTHING
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('recorded', v_id IS NOT NULL, 'kind', v_kind, 'duplicate', v_id IS NULL);
END;
$function$;
REVOKE ALL ON FUNCTION public.finance_record_store_event(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finance_record_store_event(jsonb) TO service_role;

-- ---------------------------------------------------------------------------
-- 4. Import history
-- ---------------------------------------------------------------------------

-- Premium purchases, renewals and refunds already in subscription_events.
-- Older webhook versions stored the US-dollar price under INR; when an INR
-- amount is under a fifth of the list price, the list price is used and the
-- row is marked as an estimate.
INSERT INTO private.finance_transactions(
  provider_event_id, source, occurred_at, user_id, kind, product_kind, product_id, event_type,
  currency, amount, is_estimated, estimate_note
)
SELECT
  coalesce(se.provider_event_id, 'history:' || se.id::text),
  'history_import',
  coalesce(to_timestamp(se.event_timestamp_ms / 1000.0), se.created_at),
  se.user_id,
  CASE se.event_type WHEN 'INITIAL_PURCHASE' THEN 'subscription_new'
                     WHEN 'RENEWAL' THEN 'subscription_renewal' ELSE 'refund' END,
  private.finance_product_kind(se.product_id),
  se.product_id,
  se.event_type,
  coalesce(nullif(upper(se.currency), ''), 'UNKNOWN'),
  CASE WHEN suspect.yes THEN sign(se.price) * pl.list_price ELSE round(se.price, 2) END,
  suspect.yes,
  CASE WHEN suspect.yes THEN 'Recorded in US dollars by an older webhook; list price used.' END
FROM public.subscription_events se
LEFT JOIN private.finance_price_list pl ON pl.product_id = private.finance_base_product(se.product_id)
CROSS JOIN LATERAL (
  SELECT coalesce(upper(se.currency) = 'INR' AND pl.list_price IS NOT NULL
                  AND abs(se.price) < pl.list_price / 5, false) AS yes
) suspect
WHERE se.price IS NOT NULL
  AND ((se.event_type IN ('INITIAL_PURCHASE', 'RENEWAL') AND se.price > 0)
       OR (se.event_type = 'REFUND' AND se.price < 0))
ON CONFLICT (provider_event_id) DO NOTHING;

-- Call packs credited before this ledger existed: no price was stored, so
-- the list price is used.
INSERT INTO private.finance_transactions(
  provider_event_id, source, occurred_at, user_id, kind, product_kind, product_id, event_type,
  currency, amount, is_estimated, estimate_note, transaction_id
)
SELECT
  coalesce(cl.provider_event_id, 'history:call_ledger:' || cl.id::text),
  'history_import',
  cl.created_at,
  cl.user_id,
  CASE cl.kind WHEN 'pack_purchase' THEN 'pack_sale' ELSE 'refund' END,
  'call_pack',
  cl.product_id,
  CASE cl.kind WHEN 'pack_purchase' THEN 'NON_RENEWING_PURCHASE' ELSE 'CANCELLATION' END,
  'INR',
  CASE cl.kind WHEN 'pack_purchase' THEN pl.list_price ELSE -pl.list_price END,
  true,
  'Pack price was not stored before 30 Nov 2026; list price used.',
  cl.transaction_id
FROM private.call_ledger cl
JOIN private.finance_price_list pl ON pl.product_id = private.finance_base_product(cl.product_id)
WHERE cl.kind IN ('pack_purchase', 'pack_refund')
ON CONFLICT (provider_event_id) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 5. Staff reads
-- ---------------------------------------------------------------------------

CREATE FUNCTION private.finance_assert_owner()
RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin']) THEN
    RAISE EXCEPTION 'Super admin authorization required' USING ERRCODE = '42501';
  END IF;
END;
$function$;
REVOKE ALL ON FUNCTION private.finance_assert_owner() FROM PUBLIC, anon, authenticated;

CREATE FUNCTION private.finance_check_range(p_from date, p_to date)
RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 1830 THEN
    RAISE EXCEPTION 'invalid_date_range' USING ERRCODE = '22023';
  END IF;
END;
$function$;
REVOKE ALL ON FUNCTION private.finance_check_range(date, date) FROM PUBLIC, anon, authenticated;

-- Everything the Money page shows for a date range (IST calendar days,
-- both ends included). Sandbox purchases are left out unless asked for;
-- excluded rows never count.
CREATE FUNCTION public.admin_finance_overview(p_from date, p_to date, p_include_sandbox boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s private.finance_settings;
  v_start timestamptz := private.finance_ist_start(p_from);
  v_end timestamptz := private.finance_ist_start(p_to + 1);
  v_today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
  v_fy_start date;
  v_result jsonb;
BEGIN
  PERFORM private.finance_assert_owner();
  PERFORM private.finance_check_range(p_from, p_to);
  SELECT * INTO s FROM private.finance_settings;
  v_fy_start := private.finance_fy_start(v_today, s.fy_start_month);

  WITH tx AS (
    SELECT t.*,
           (t.occurred_at AT TIME ZONE 'Asia/Kolkata')::date AS day,
           date_trunc('month', t.occurred_at AT TIME ZONE 'Asia/Kolkata')::date AS month,
           private.finance_expected_proceeds(t.amount, t.store_tax_rate, t.store_commission_rate, s.store_fee_percent) AS proceeds,
           CASE WHEN s.gst_registered AND (t.occurred_at AT TIME ZONE 'Asia/Kolkata')::date >= s.gst_registered_from
                THEN t.amount * s.gst_rate / (100 + s.gst_rate) ELSE 0 END AS gst_due,
           coalesce(t.amount * t.store_tax_rate, 0) AS store_tax
    FROM private.finance_transactions t
    WHERE NOT t.excluded
      AND (p_include_sandbox OR coalesce(t.environment, '') <> 'SANDBOX')
  ),
  rng AS (SELECT * FROM tx WHERE tx.occurred_at >= v_start AND tx.occurred_at < v_end),
  inr AS (SELECT * FROM rng WHERE rng.currency = 'INR'),
  exp AS (
    SELECT e.*, date_trunc('month', e.spent_on)::date AS month
    FROM private.finance_expenses e
    WHERE e.deleted_at IS NULL AND e.spent_on BETWEEN p_from AND p_to
  ),
  pay AS (
    SELECT p.* FROM private.finance_payouts p
    WHERE p.deleted_at IS NULL AND p.period_month BETWEEN date_trunc('month', p_from)::date AND p_to
  ),
  months AS (
    SELECT generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month')::date AS month
  ),
  latest_plan AS (
    SELECT u.id, u.subscription_status,
           (SELECT private.finance_base_product(se.product_id)
              FROM public.subscription_events se
             WHERE se.user_id = u.id AND se.event_type IN ('INITIAL_PURCHASE', 'RENEWAL', 'PRODUCT_CHANGE')
             ORDER BY se.event_timestamp_ms DESC NULLS LAST LIMIT 1) AS product
    FROM public.users u
    WHERE u.subscription_status IN ('active', 'grace')
  )
  SELECT jsonb_build_object(
    'range', jsonb_build_object('from', p_from, 'to', p_to, 'include_sandbox', p_include_sandbox),
    'settings', jsonb_build_object(
      'gst_registered', s.gst_registered, 'gst_registered_from', s.gst_registered_from,
      'gstin', s.gstin, 'gst_rate', s.gst_rate, 'gst_threshold_inr', s.gst_threshold_inr,
      'gst_warning_inr', s.gst_warning_inr, 'store_fee_percent', s.store_fee_percent,
      'fy_start_month', s.fy_start_month, 'updated_at', s.updated_at),
    'totals', (
      SELECT jsonb_build_object(
        'gross_sales', coalesce(sum(amount) FILTER (WHERE kind <> 'refund'), 0),
        'refunds', coalesce(-sum(amount) FILTER (WHERE kind = 'refund'), 0),
        'net_sales', coalesce(sum(amount), 0),
        'premium_sales', coalesce(sum(amount) FILTER (WHERE product_kind = 'premium'), 0),
        'pack_sales', coalesce(sum(amount) FILTER (WHERE product_kind = 'call_pack'), 0),
        'store_fees', coalesce(sum(amount - proceeds - store_tax), 0),
        'store_tax', coalesce(sum(store_tax), 0),
        'expected_proceeds', coalesce(sum(proceeds), 0),
        'gst_due', coalesce(sum(gst_due), 0),
        'transactions', count(*),
        'new_subscriptions', count(*) FILTER (WHERE kind = 'subscription_new'),
        'renewals', count(*) FILTER (WHERE kind = 'subscription_renewal'),
        'pack_sales_count', count(*) FILTER (WHERE kind = 'pack_sale'),
        'refunds_count', count(*) FILTER (WHERE kind = 'refund'),
        'paying_members', count(DISTINCT user_id) FILTER (WHERE kind <> 'refund'),
        'estimated_rows', count(*) FILTER (WHERE is_estimated),
        'expenses', (SELECT coalesce(sum(amount_inr), 0) FROM exp),
        'expenses_gst', (SELECT coalesce(sum(gst_paid_inr), 0) FROM exp),
        'payouts', (SELECT coalesce(sum(amount_inr), 0) FROM pay)
      ) FROM inr
    ),
    'other_currencies', coalesce((
      SELECT jsonb_agg(jsonb_build_object('currency', c.currency, 'net_sales', c.net, 'transactions', c.n) ORDER BY c.net DESC)
      FROM (SELECT currency, sum(amount) AS net, count(*) AS n FROM rng WHERE currency <> 'INR' GROUP BY currency) c
    ), '[]'::jsonb),
    'monthly', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
        'month', m.month,
        'premium', coalesce(t.premium, 0), 'packs', coalesce(t.packs, 0),
        'refunds', coalesce(t.refunds, 0), 'net_sales', coalesce(t.net, 0),
        'store_fees', coalesce(t.fees, 0), 'store_tax', coalesce(t.tax, 0),
        'expected_proceeds', coalesce(t.proceeds, 0), 'gst_due', coalesce(t.gst, 0),
        'expenses', coalesce(e.total, 0), 'expenses_gst', coalesce(e.gst, 0),
        'payouts', coalesce(p.total, 0),
        'profit', coalesce(t.proceeds, 0) - coalesce(t.gst, 0) - coalesce(e.total, 0),
        'new_subscriptions', coalesce(t.new_subs, 0), 'renewals', coalesce(t.renewals, 0),
        'pack_sales_count', coalesce(t.packs_n, 0), 'refunds_count', coalesce(t.refunds_n, 0),
        'paying_members', coalesce(t.payers, 0)
      ) ORDER BY m.month), '[]'::jsonb)
      FROM months m
      LEFT JOIN (
        SELECT month,
               sum(amount) FILTER (WHERE product_kind = 'premium' AND kind <> 'refund') AS premium,
               sum(amount) FILTER (WHERE product_kind <> 'premium' AND kind <> 'refund') AS packs,
               -sum(amount) FILTER (WHERE kind = 'refund') AS refunds,
               sum(amount) AS net,
               sum(amount - proceeds - store_tax) AS fees,
               sum(store_tax) AS tax,
               sum(proceeds) AS proceeds,
               sum(gst_due) AS gst,
               count(*) FILTER (WHERE kind = 'subscription_new') AS new_subs,
               count(*) FILTER (WHERE kind = 'subscription_renewal') AS renewals,
               count(*) FILTER (WHERE kind = 'pack_sale') AS packs_n,
               count(*) FILTER (WHERE kind = 'refund') AS refunds_n,
               count(DISTINCT user_id) FILTER (WHERE kind <> 'refund') AS payers
        FROM inr GROUP BY month
      ) t ON t.month = m.month
      LEFT JOIN (SELECT month, sum(amount_inr) AS total, sum(gst_paid_inr) AS gst FROM exp GROUP BY month) e ON e.month = m.month
      LEFT JOIN (SELECT period_month AS month, sum(amount_inr) AS total FROM pay GROUP BY period_month) p ON p.month = m.month
    ),
    'products', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
        'product_id', x.product, 'label', coalesce(pl.label, x.product), 'kind', x.product_kind,
        'sales', x.sales, 'gross', x.gross, 'refunds', x.refunds, 'net', x.net
      ) ORDER BY coalesce(pl.sort_order, 99), x.product)
      FROM (
        SELECT private.finance_base_product(product_id) AS product, product_kind,
               count(*) FILTER (WHERE kind <> 'refund') AS sales,
               coalesce(sum(amount) FILTER (WHERE kind <> 'refund'), 0) AS gross,
               coalesce(-sum(amount) FILTER (WHERE kind = 'refund'), 0) AS refunds,
               sum(amount) AS net
        FROM inr GROUP BY 1, 2
      ) x LEFT JOIN private.finance_price_list pl ON pl.product_id = x.product
    ), '[]'::jsonb),
    'expense_categories', coalesce((
      SELECT jsonb_agg(jsonb_build_object('category', c.category, 'total', c.total, 'gst', c.gst, 'count', c.n) ORDER BY c.total DESC)
      FROM (SELECT category, sum(amount_inr) AS total, sum(gst_paid_inr) AS gst, count(*) AS n FROM exp GROUP BY category) c
    ), '[]'::jsonb),
    'running_costs', (
      SELECT jsonb_build_object(
        'monthly', coalesce(sum(CASE WHEN r.recurring = 'monthly' THEN r.amount_inr ELSE r.amount_inr / 12 END), 0),
        'items', coalesce(jsonb_agg(jsonb_build_object('vendor', r.vendor, 'category', r.category,
                   'recurring', r.recurring, 'amount_inr', r.amount_inr, 'last_paid', r.spent_on)
                   ORDER BY r.amount_inr DESC), '[]'::jsonb))
      FROM (
        SELECT DISTINCT ON (lower(e.vendor), e.recurring) e.vendor, e.category, e.recurring, e.amount_inr, e.spent_on
        FROM private.finance_expenses e
        WHERE e.deleted_at IS NULL AND e.recurring <> 'none'
          AND e.spent_on >= v_today - CASE WHEN e.recurring = 'monthly' THEN 62 ELSE 400 END
        ORDER BY lower(e.vendor), e.recurring, e.spent_on DESC
      ) r
    ),
    'gst_tracker', (
      SELECT jsonb_build_object(
        'fy_start', v_fy_start,
        'fy_end', (v_fy_start + interval '1 year' - interval '1 day')::date,
        'fy_turnover', coalesce(sum(amount) FILTER (WHERE occurred_at >= private.finance_ist_start(v_fy_start)), 0),
        'rolling_12m_turnover', coalesce(sum(amount) FILTER (WHERE occurred_at >= private.finance_ist_start((v_today - interval '12 months')::date)), 0),
        'last_3m_average', coalesce(sum(amount) FILTER (
            WHERE occurred_at >= private.finance_ist_start((date_trunc('month', v_today) - interval '3 months')::date)
              AND occurred_at < private.finance_ist_start(date_trunc('month', v_today)::date)), 0) / 3,
        'threshold', s.gst_threshold_inr,
        'warning', s.gst_warning_inr,
        'registered', s.gst_registered
      ) FROM tx WHERE tx.currency = 'INR'
    ),
    'subscribers', (
      SELECT jsonb_build_object(
        'active', count(*) FILTER (WHERE lp.subscription_status = 'active'),
        'grace', count(*) FILTER (WHERE lp.subscription_status = 'grace'),
        'by_plan', coalesce((
          SELECT jsonb_object_agg(coalesce(q.product, 'unknown'), q.n)
          FROM (SELECT product, count(*) AS n FROM latest_plan GROUP BY product) q), '{}'::jsonb),
        'mrr_estimate', coalesce(sum(CASE WHEN pl.months IS NOT NULL AND pl.months > 0
                                          THEN pl.list_price / pl.months ELSE 0 END), 0)
      )
      FROM latest_plan lp
      LEFT JOIN private.finance_price_list pl ON pl.product_id = lp.product AND pl.kind = 'premium'
    ),
    'reconciliation', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
        'month', m.month,
        'expected', round(coalesce(t.proceeds, 0), 2),
        'received', coalesce(p.total, 0),
        'difference', round(coalesce(p.total, 0) - coalesce(t.proceeds, 0), 2),
        'payout_count', coalesce(p.n, 0)
      ) ORDER BY m.month DESC), '[]'::jsonb)
      FROM months m
      LEFT JOIN (SELECT month, sum(proceeds) AS proceeds FROM inr GROUP BY month) t ON t.month = m.month
      LEFT JOIN (SELECT period_month AS month, sum(amount_inr) AS total, count(*) AS n FROM pay GROUP BY period_month) p ON p.month = m.month
    ),
    'data_quality', jsonb_build_object(
      'excluded', (SELECT count(*) FROM private.finance_transactions WHERE excluded),
      'sandbox', (SELECT count(*) FROM private.finance_transactions WHERE environment = 'SANDBOX'),
      'estimated', (SELECT count(*) FROM private.finance_transactions WHERE is_estimated AND NOT excluded),
      'unknown_environment', (SELECT count(*) FROM private.finance_transactions WHERE environment IS NULL AND NOT excluded),
      'unclaimed_packs', (SELECT count(*) FROM private.call_pack_unclaimed WHERE claimed_at IS NULL),
      'first_recorded', (SELECT min(occurred_at) FROM private.finance_transactions),
      'last_recorded', (SELECT max(occurred_at) FROM private.finance_transactions)
    )
  ) INTO v_result;

  RETURN v_result;
END;
$function$;

-- One page of the transaction ledger. p_kind: a kind, 'premium',
-- 'call_pack', 'excluded' or NULL for all. p_query matches a member id,
-- transaction id, event id or product.
CREATE FUNCTION public.admin_finance_transactions(
  p_from date, p_to date, p_kind text DEFAULT NULL, p_query text DEFAULT NULL,
  p_include_sandbox boolean DEFAULT false, p_limit integer DEFAULT 100, p_offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s private.finance_settings;
  v_q text := nullif(trim(coalesce(p_query, '')), '');
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 500);
  v_offset integer := greatest(coalesce(p_offset, 0), 0);
  v_result jsonb;
BEGIN
  PERFORM private.finance_assert_owner();
  PERFORM private.finance_check_range(p_from, p_to);
  SELECT * INTO s FROM private.finance_settings;

  WITH f AS (
    SELECT t.*
    FROM private.finance_transactions t
    WHERE t.occurred_at >= private.finance_ist_start(p_from)
      AND t.occurred_at < private.finance_ist_start(p_to + 1)
      AND (p_include_sandbox OR coalesce(t.environment, '') <> 'SANDBOX' OR p_kind = 'excluded')
      AND CASE coalesce(p_kind, '')
            WHEN '' THEN true
            WHEN 'excluded' THEN t.excluded
            WHEN 'premium' THEN t.product_kind = 'premium'
            WHEN 'call_pack' THEN t.product_kind = 'call_pack'
            WHEN 'estimated' THEN t.is_estimated
            ELSE t.kind = p_kind
          END
      AND (v_q IS NULL
           OR t.user_id::text = lower(v_q)
           OR t.app_user_id = v_q
           OR t.transaction_id = v_q
           OR t.original_transaction_id = v_q
           OR t.provider_event_id = v_q
           OR t.product_id ILIKE '%' || replace(replace(v_q, '%', ''), '_', '\_') || '%')
  )
  SELECT jsonb_build_object(
    'total', (SELECT count(*) FROM f),
    'sum', (SELECT coalesce(sum(amount) FILTER (WHERE NOT excluded AND currency = 'INR'), 0) FROM f),
    'rows', coalesce((
      SELECT jsonb_agg(row_data ORDER BY occurred_at DESC, id)
      FROM (
        SELECT f.occurred_at, f.id, jsonb_build_object(
          'id', f.id, 'occurred_at', f.occurred_at, 'kind', f.kind, 'product_kind', f.product_kind,
          'product_id', f.product_id, 'label', coalesce(pl.label, f.product_id),
          'user_id', f.user_id, 'member_name', pr.first_name,
          'currency', f.currency, 'amount', f.amount,
          'store_tax_rate', f.store_tax_rate, 'store_commission_rate', f.store_commission_rate,
          'expected_proceeds', round(private.finance_expected_proceeds(f.amount, f.store_tax_rate, f.store_commission_rate, s.store_fee_percent), 2),
          'store', f.store, 'environment', f.environment, 'country_code', f.country_code,
          'period_type', f.period_type, 'renewal_number', f.renewal_number, 'offer_code', f.offer_code,
          'transaction_id', f.transaction_id, 'provider_event_id', f.provider_event_id,
          'source', f.source, 'is_estimated', f.is_estimated, 'estimate_note', f.estimate_note,
          'excluded', f.excluded, 'excluded_reason', f.excluded_reason, 'excluded_at', f.excluded_at
        ) AS row_data
        FROM f
        LEFT JOIN private.finance_price_list pl ON pl.product_id = private.finance_base_product(f.product_id)
        LEFT JOIN public.profiles pr ON pr.user_id = f.user_id
        ORDER BY f.occurred_at DESC, f.id
        LIMIT v_limit OFFSET v_offset
      ) page
    ), '[]'::jsonb)
  ) INTO v_result;
  RETURN v_result;
END;
$function$;

CREATE FUNCTION public.admin_finance_expenses(p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM private.finance_assert_owner();
  PERFORM private.finance_check_range(p_from, p_to);
  RETURN coalesce((
    SELECT jsonb_agg(to_jsonb(e) - 'deleted_at' - 'deleted_by' - 'deleted_reason' ORDER BY e.spent_on DESC, e.created_at DESC)
    FROM private.finance_expenses e
    WHERE e.deleted_at IS NULL AND e.spent_on BETWEEN p_from AND p_to
  ), '[]'::jsonb);
END;
$function$;

CREATE FUNCTION public.admin_finance_payouts(p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM private.finance_assert_owner();
  PERFORM private.finance_check_range(p_from, p_to);
  RETURN coalesce((
    SELECT jsonb_agg(to_jsonb(p) - 'deleted_at' - 'deleted_by' - 'deleted_reason' ORDER BY p.period_month DESC, p.received_on DESC)
    FROM private.finance_payouts p
    WHERE p.deleted_at IS NULL AND p.period_month BETWEEN date_trunc('month', p_from)::date AND p_to
  ), '[]'::jsonb);
END;
$function$;

-- ---------------------------------------------------------------------------
-- 6. Staff changes (all audited)
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.admin_finance_save_expense(
  p_id uuid, p_spent_on date, p_vendor text, p_category text, p_description text,
  p_currency text, p_amount numeric, p_amount_inr numeric, p_gst_paid_inr numeric,
  p_invoice_ref text, p_payment_method text, p_recurring text
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
  v_before jsonb;
  v_currency text := upper(coalesce(nullif(trim(p_currency), ''), 'INR'));
  v_amount_inr numeric := CASE WHEN upper(coalesce(nullif(trim(p_currency), ''), 'INR')) = 'INR'
                               THEN p_amount ELSE p_amount_inr END;
BEGIN
  PERFORM private.finance_assert_owner();
  IF p_spent_on IS NULL OR p_spent_on > (now() AT TIME ZONE 'Asia/Kolkata')::date + 31 THEN
    RAISE EXCEPTION 'invalid_date' USING ERRCODE = '22023';
  END IF;
  IF v_amount_inr IS NULL OR v_amount_inr <= 0 THEN
    RAISE EXCEPTION 'amount_inr_required' USING ERRCODE = '22023';
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO private.finance_expenses(spent_on, vendor, category, description, currency, amount,
      amount_inr, gst_paid_inr, invoice_ref, payment_method, recurring, created_by, updated_by)
    VALUES (p_spent_on, trim(p_vendor), p_category, nullif(trim(p_description), ''), v_currency, p_amount,
      v_amount_inr, coalesce(p_gst_paid_inr, 0), nullif(trim(p_invoice_ref), ''), coalesce(p_payment_method, 'card'),
      coalesce(p_recurring, 'none'), auth.uid(), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    SELECT to_jsonb(e) INTO v_before FROM private.finance_expenses e WHERE e.id = p_id AND e.deleted_at IS NULL FOR UPDATE;
    IF v_before IS NULL THEN RAISE EXCEPTION 'expense_not_found' USING ERRCODE = 'P0002'; END IF;
    UPDATE private.finance_expenses SET
      spent_on = p_spent_on, vendor = trim(p_vendor), category = p_category,
      description = nullif(trim(p_description), ''), currency = v_currency, amount = p_amount,
      amount_inr = v_amount_inr, gst_paid_inr = coalesce(p_gst_paid_inr, 0),
      invoice_ref = nullif(trim(p_invoice_ref), ''), payment_method = coalesce(p_payment_method, 'card'),
      recurring = coalesce(p_recurring, 'none'), updated_by = auth.uid(), updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;

  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, details, before_state, after_state)
  SELECT auth.uid(), public.current_admin_role(),
         CASE WHEN p_id IS NULL THEN 'finance_expense_added' ELSE 'finance_expense_updated' END,
         jsonb_build_object('expense_id', v_id, 'vendor', e.vendor, 'amount_inr', e.amount_inr),
         v_before, to_jsonb(e)
  FROM private.finance_expenses e WHERE e.id = v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION public.admin_finance_delete_expense(p_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_before jsonb;
BEGIN
  PERFORM private.finance_assert_owner();
  IF length(trim(coalesce(p_reason, ''))) < 5 THEN
    RAISE EXCEPTION 'reason_required' USING ERRCODE = '22023';
  END IF;
  SELECT to_jsonb(e) INTO v_before FROM private.finance_expenses e WHERE e.id = p_id AND e.deleted_at IS NULL FOR UPDATE;
  IF v_before IS NULL THEN RAISE EXCEPTION 'expense_not_found' USING ERRCODE = 'P0002'; END IF;
  UPDATE private.finance_expenses
     SET deleted_at = now(), deleted_by = auth.uid(), deleted_reason = left(trim(p_reason), 500)
   WHERE id = p_id;
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, details, before_state)
  VALUES (auth.uid(), public.current_admin_role(), 'finance_expense_removed',
          jsonb_build_object('expense_id', p_id, 'reason', left(trim(p_reason), 500)), v_before);
END;
$function$;

-- Copies last month's monthly running costs into p_month (first day), once
-- per vendor. Returns how many were added.
CREATE FUNCTION public.admin_finance_copy_recurring(p_month date)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_month date := date_trunc('month', p_month)::date;
  v_count integer;
BEGIN
  PERFORM private.finance_assert_owner();
  IF p_month IS NULL THEN RAISE EXCEPTION 'invalid_date' USING ERRCODE = '22023'; END IF;
  INSERT INTO private.finance_expenses(spent_on, vendor, category, description, currency, amount,
    amount_inr, gst_paid_inr, invoice_ref, payment_method, recurring, created_by, updated_by)
  SELECT DISTINCT ON (lower(e.vendor))
         v_month + least(extract(day FROM e.spent_on)::int - 1, (v_month + interval '1 month' - interval '1 day')::date - v_month),
         e.vendor, e.category, e.description, e.currency, e.amount, e.amount_inr, e.gst_paid_inr,
         NULL, e.payment_method, 'monthly', auth.uid(), auth.uid()
  FROM private.finance_expenses e
  WHERE e.deleted_at IS NULL AND e.recurring = 'monthly'
    AND e.spent_on >= (v_month - interval '1 month')::date AND e.spent_on < v_month
    AND NOT EXISTS (
      SELECT 1 FROM private.finance_expenses x
      WHERE x.deleted_at IS NULL AND lower(x.vendor) = lower(e.vendor) AND x.recurring = 'monthly'
        AND x.spent_on >= v_month AND x.spent_on < (v_month + interval '1 month')::date)
  ORDER BY lower(e.vendor), e.spent_on DESC;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, details)
  VALUES (auth.uid(), public.current_admin_role(), 'finance_recurring_copied',
          jsonb_build_object('month', v_month, 'added', v_count));
  RETURN v_count;
END;
$function$;

CREATE FUNCTION public.admin_finance_save_payout(
  p_id uuid, p_received_on date, p_source text, p_period_month date, p_amount_inr numeric,
  p_reference text, p_note text
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
  v_before jsonb;
BEGIN
  PERFORM private.finance_assert_owner();
  IF p_received_on IS NULL OR p_period_month IS NULL OR p_amount_inr IS NULL OR p_amount_inr = 0 THEN
    RAISE EXCEPTION 'invalid_payout' USING ERRCODE = '22023';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO private.finance_payouts(received_on, source, period_month, amount_inr, reference, note, created_by, updated_by)
    VALUES (p_received_on, coalesce(p_source, 'google_play'), date_trunc('month', p_period_month)::date, p_amount_inr,
            nullif(trim(p_reference), ''), nullif(trim(p_note), ''), auth.uid(), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    SELECT to_jsonb(p) INTO v_before FROM private.finance_payouts p WHERE p.id = p_id AND p.deleted_at IS NULL FOR UPDATE;
    IF v_before IS NULL THEN RAISE EXCEPTION 'payout_not_found' USING ERRCODE = 'P0002'; END IF;
    UPDATE private.finance_payouts SET
      received_on = p_received_on, source = coalesce(p_source, 'google_play'),
      period_month = date_trunc('month', p_period_month)::date, amount_inr = p_amount_inr,
      reference = nullif(trim(p_reference), ''), note = nullif(trim(p_note), ''),
      updated_by = auth.uid(), updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
  END IF;
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, details, before_state, after_state)
  SELECT auth.uid(), public.current_admin_role(),
         CASE WHEN p_id IS NULL THEN 'finance_payout_added' ELSE 'finance_payout_updated' END,
         jsonb_build_object('payout_id', v_id, 'period_month', p.period_month, 'amount_inr', p.amount_inr),
         v_before, to_jsonb(p)
  FROM private.finance_payouts p WHERE p.id = v_id;
  RETURN v_id;
END;
$function$;

CREATE FUNCTION public.admin_finance_delete_payout(p_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_before jsonb;
BEGIN
  PERFORM private.finance_assert_owner();
  IF length(trim(coalesce(p_reason, ''))) < 5 THEN
    RAISE EXCEPTION 'reason_required' USING ERRCODE = '22023';
  END IF;
  SELECT to_jsonb(p) INTO v_before FROM private.finance_payouts p WHERE p.id = p_id AND p.deleted_at IS NULL FOR UPDATE;
  IF v_before IS NULL THEN RAISE EXCEPTION 'payout_not_found' USING ERRCODE = 'P0002'; END IF;
  UPDATE private.finance_payouts
     SET deleted_at = now(), deleted_by = auth.uid(), deleted_reason = left(trim(p_reason), 500)
   WHERE id = p_id;
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, details, before_state)
  VALUES (auth.uid(), public.current_admin_role(), 'finance_payout_removed',
          jsonb_build_object('payout_id', p_id, 'reason', left(trim(p_reason), 500)), v_before);
END;
$function$;

-- Leave a row out of every total (a test purchase, a duplicate) or bring it
-- back. The row itself is never changed or deleted.
CREATE FUNCTION public.admin_finance_set_excluded(p_id uuid, p_excluded boolean, p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_before jsonb;
BEGIN
  PERFORM private.finance_assert_owner();
  IF length(trim(coalesce(p_reason, ''))) < 5 THEN
    RAISE EXCEPTION 'reason_required' USING ERRCODE = '22023';
  END IF;
  SELECT to_jsonb(t) INTO v_before FROM private.finance_transactions t WHERE t.id = p_id FOR UPDATE;
  IF v_before IS NULL THEN RAISE EXCEPTION 'transaction_not_found' USING ERRCODE = 'P0002'; END IF;
  UPDATE private.finance_transactions SET
    excluded = coalesce(p_excluded, false),
    excluded_reason = CASE WHEN coalesce(p_excluded, false) THEN left(trim(p_reason), 500) END,
    excluded_by = CASE WHEN coalesce(p_excluded, false) THEN auth.uid() END,
    excluded_at = CASE WHEN coalesce(p_excluded, false) THEN now() END
  WHERE id = p_id;
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, target_user_id, details)
  VALUES (auth.uid(), public.current_admin_role(),
          CASE WHEN coalesce(p_excluded, false) THEN 'finance_transaction_excluded' ELSE 'finance_transaction_included' END,
          (v_before->>'user_id')::uuid,
          jsonb_build_object('transaction_id', p_id, 'amount', v_before->'amount', 'reason', left(trim(p_reason), 500)));
END;
$function$;

CREATE FUNCTION public.admin_finance_update_settings(p_settings jsonb, p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_before jsonb;
BEGIN
  PERFORM private.finance_assert_owner();
  IF length(trim(coalesce(p_reason, ''))) < 5 THEN
    RAISE EXCEPTION 'reason_required' USING ERRCODE = '22023';
  END IF;
  SELECT to_jsonb(s) INTO v_before FROM private.finance_settings s FOR UPDATE;
  UPDATE private.finance_settings SET
    gst_registered = coalesce((p_settings->>'gst_registered')::boolean, gst_registered),
    gst_registered_from = CASE WHEN p_settings ? 'gst_registered_from'
                               THEN nullif(p_settings->>'gst_registered_from', '')::date ELSE gst_registered_from END,
    gstin = CASE WHEN p_settings ? 'gstin' THEN nullif(upper(trim(p_settings->>'gstin')), '') ELSE gstin END,
    gst_rate = coalesce((p_settings->>'gst_rate')::numeric, gst_rate),
    gst_threshold_inr = coalesce((p_settings->>'gst_threshold_inr')::numeric, gst_threshold_inr),
    gst_warning_inr = coalesce((p_settings->>'gst_warning_inr')::numeric, gst_warning_inr),
    store_fee_percent = coalesce((p_settings->>'store_fee_percent')::numeric, store_fee_percent),
    fy_start_month = coalesce((p_settings->>'fy_start_month')::smallint, fy_start_month),
    updated_at = now(), updated_by = auth.uid();
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, details, before_state, after_state)
  SELECT auth.uid(), public.current_admin_role(), 'finance_settings_updated',
         jsonb_build_object('reason', left(trim(p_reason), 500)), v_before, to_jsonb(s)
  FROM private.finance_settings s;
END;
$function$;

-- Rows for the accountant's spreadsheet. Every export is audited with its
-- purpose. Member names are never included; member ids are.
CREATE FUNCTION public.admin_finance_export(p_type text, p_from date, p_to date, p_purpose text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  s private.finance_settings;
  v_rows jsonb;
BEGIN
  PERFORM private.finance_assert_owner();
  PERFORM private.finance_check_range(p_from, p_to);
  IF p_type NOT IN ('transactions', 'expenses', 'payouts', 'monthly') THEN
    RAISE EXCEPTION 'Unsupported export type' USING ERRCODE = '22023';
  END IF;
  IF length(trim(coalesce(p_purpose, ''))) < 12 THEN
    RAISE EXCEPTION 'Export purpose must be specific' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO s FROM private.finance_settings;

  IF p_type = 'transactions' THEN
    SELECT coalesce(jsonb_agg(r ORDER BY r->>'date_ist', r->>'time_ist'), '[]'::jsonb) INTO v_rows FROM (
      SELECT jsonb_build_object(
        'date_ist', to_char(t.occurred_at AT TIME ZONE 'Asia/Kolkata', 'YYYY-MM-DD'),
        'time_ist', to_char(t.occurred_at AT TIME ZONE 'Asia/Kolkata', 'HH24:MI:SS'),
        'type', t.kind, 'product', coalesce(pl.label, t.product_id), 'product_id', t.product_id,
        'currency', t.currency, 'amount', t.amount,
        'store_tax_rate', t.store_tax_rate, 'store_commission_rate', t.store_commission_rate,
        'expected_proceeds', round(private.finance_expected_proceeds(t.amount, t.store_tax_rate, t.store_commission_rate, s.store_fee_percent), 2),
        'gst_included', CASE WHEN s.gst_registered AND (t.occurred_at AT TIME ZONE 'Asia/Kolkata')::date >= s.gst_registered_from
                             THEN round(t.amount * s.gst_rate / (100 + s.gst_rate), 2) ELSE 0 END,
        'store', t.store, 'environment', t.environment, 'buyer_country', t.country_code,
        'member_id', t.user_id, 'transaction_id', t.transaction_id, 'event_id', t.provider_event_id,
        'estimated', t.is_estimated, 'excluded', t.excluded, 'excluded_reason', t.excluded_reason
      ) AS r
      FROM private.finance_transactions t
      LEFT JOIN private.finance_price_list pl ON pl.product_id = private.finance_base_product(t.product_id)
      WHERE t.occurred_at >= private.finance_ist_start(p_from) AND t.occurred_at < private.finance_ist_start(p_to + 1)
      ORDER BY t.occurred_at LIMIT 20000
    ) x;
  ELSIF p_type = 'expenses' THEN
    SELECT coalesce(jsonb_agg(r ORDER BY r->>'date'), '[]'::jsonb) INTO v_rows FROM (
      SELECT jsonb_build_object(
        'date', e.spent_on, 'vendor', e.vendor, 'category', e.category, 'description', e.description,
        'currency', e.currency, 'amount', e.amount, 'amount_inr', e.amount_inr,
        'gst_paid_inr', e.gst_paid_inr, 'invoice_ref', e.invoice_ref,
        'payment_method', e.payment_method, 'recurring', e.recurring
      ) AS r
      FROM private.finance_expenses e
      WHERE e.deleted_at IS NULL AND e.spent_on BETWEEN p_from AND p_to
      ORDER BY e.spent_on LIMIT 20000
    ) x;
  ELSIF p_type = 'payouts' THEN
    SELECT coalesce(jsonb_agg(r ORDER BY r->>'received_on'), '[]'::jsonb) INTO v_rows FROM (
      SELECT jsonb_build_object(
        'received_on', p.received_on, 'for_month', to_char(p.period_month, 'YYYY-MM'),
        'source', p.source, 'amount_inr', p.amount_inr, 'reference', p.reference, 'note', p.note
      ) AS r
      FROM private.finance_payouts p
      WHERE p.deleted_at IS NULL AND p.period_month BETWEEN date_trunc('month', p_from)::date AND p_to
      ORDER BY p.received_on LIMIT 20000
    ) x;
  ELSE
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'month', to_char((m->>'month')::date, 'YYYY-MM'),
      'premium_sales', m->'premium', 'pack_sales', m->'packs', 'refunds', m->'refunds',
      'net_sales', m->'net_sales', 'store_fees', m->'store_fees', 'store_tax', m->'store_tax',
      'expected_proceeds', m->'expected_proceeds', 'gst_due', m->'gst_due',
      'payouts_received', m->'payouts', 'expenses', m->'expenses', 'gst_paid_on_expenses', m->'expenses_gst',
      'profit_before_income_tax', m->'profit', 'new_subscriptions', m->'new_subscriptions',
      'renewals', m->'renewals', 'pack_sales_count', m->'pack_sales_count', 'refunds_count', m->'refunds_count'
    )), '[]'::jsonb)
    INTO v_rows
    FROM jsonb_array_elements(public.admin_finance_overview(p_from, p_to, false)->'monthly') m;
  END IF;

  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, details)
  VALUES (auth.uid(), public.current_admin_role(), 'finance_export',
          jsonb_build_object('export_type', p_type, 'from', p_from, 'to', p_to,
                             'rows', jsonb_array_length(v_rows), 'purpose', left(trim(p_purpose), 300)));
  RETURN v_rows;
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_finance_overview(date, date, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_transactions(date, date, text, text, boolean, integer, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_expenses(date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_payouts(date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_save_expense(uuid, date, text, text, text, text, numeric, numeric, numeric, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_delete_expense(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_copy_recurring(date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_save_payout(uuid, date, text, date, numeric, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_delete_payout(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_set_excluded(uuid, boolean, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_update_settings(jsonb, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_finance_export(text, date, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_finance_overview(date, date, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_transactions(date, date, text, text, boolean, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_expenses(date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_payouts(date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_save_expense(uuid, date, text, text, text, text, numeric, numeric, numeric, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_delete_expense(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_copy_recurring(date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_save_payout(uuid, date, text, date, numeric, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_delete_payout(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_set_excluded(uuid, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_update_settings(jsonb, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_export(text, date, date, text) TO authenticated;
