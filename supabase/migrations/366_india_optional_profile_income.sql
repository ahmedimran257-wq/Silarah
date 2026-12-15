-- Optional, self-reported annual income in INR. Use the existing reference
-- table and owner-only write path. Never change a member's current choice.
-- Existing catalogs (including customized labels) remain authoritative.
INSERT INTO public.income_brackets (country_code, rank, label_en)
SELECT 'IN', bands.rank, bands.label
FROM (VALUES
  (1, '< ₹2,50,000'),
  (2, '₹2,50,000 – ₹4,99,999'),
  (3, '₹5,00,000 – ₹9,99,999'),
  (4, '₹10,00,000 – ₹14,99,999'),
  (5, '₹15,00,000 – ₹24,99,999'),
  (6, '₹25,00,000 – ₹49,99,999'),
  (7, '₹50,00,000 – ₹99,99,999'),
  (8, '₹1,00,00,000+')
) AS bands(rank, label)
WHERE EXISTS (SELECT 1 FROM public.countries WHERE iso_code = 'IN')
  AND NOT EXISTS (SELECT 1 FROM public.income_brackets WHERE country_code = 'IN')
ON CONFLICT (country_code, rank) DO NOTHING;
