-- RevenueCat reports both supplied deductions as shares of the gross price.
-- When the store commission is missing, estimate the configured fee on the
-- amount left after known store tax. Keep signed amounts for refunds.
CREATE OR REPLACE FUNCTION private.finance_expected_proceeds(
  p_amount numeric, p_tax_rate numeric, p_commission_rate numeric, p_default_fee_percent numeric
) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT CASE WHEN p_commission_rate IS NOT NULL
    THEN p_amount * (1 - coalesce(p_tax_rate, 0) - p_commission_rate)
    ELSE p_amount * (1 - coalesce(p_tax_rate, 0)) * (1 - p_default_fee_percent / 100)
  END;
$function$;
