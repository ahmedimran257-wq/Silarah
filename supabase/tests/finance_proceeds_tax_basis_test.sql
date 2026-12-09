DO $test$
BEGIN
  IF EXISTS (
    SELECT 1 FROM (VALUES
      (100, .10, .15, 75.00), (100, .10, NULL, 76.50), (100, .10, 0, 90),
      (100, NULL, .15, 85), (100, NULL, NULL, 85), (100, 0, 0, 100),
      (-100, .10, .15, -75), (-100, .10, NULL, -76.50), (19, .125, .13125, 14.13125)
    ) c(amount, tax, commission, expected)
    WHERE private.finance_expected_proceeds(c.amount,c.tax,c.commission,15) IS DISTINCT FROM c.expected
  ) THEN RAISE EXCEPTION 'store proceeds estimate mismatch'; END IF;
END;
$test$;
SELECT '1..1';
SELECT 'ok 1 - nine signed proceeds examples';
SELECT 'passed: nine signed proceeds examples' AS result;
