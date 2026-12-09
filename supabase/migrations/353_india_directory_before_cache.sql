-- Build 50500 stops after five cached matches. Keep its nationwide directory
-- reachable even after many members have selected places with the same prefix.
-- A cached city remains selectable with its original ID and coordinates.
CREATE OR REPLACE FUNCTION public.search_cities(
  search_term text, country_filter text DEFAULT NULL, region_filter text DEFAULT NULL
)
RETURNS TABLE(id int, name text, state text, country text, country_code text,
              lat numeric, lng numeric)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT c.id, c.name::text, r.name::text, co.name::text, r.country_code::text,
         c.latitude, c.longitude
  FROM public.cities c
  JOIN public.regions r ON r.id = c.region_id
  JOIN public.countries co ON co.iso_code = r.country_code
  WHERE c.latitude IS NOT NULL AND c.longitude IS NOT NULL
    AND (country_filter IS NULL OR r.country_code = upper(country_filter))
    AND (nullif(trim(region_filter), '') IS NULL OR lower(r.name) = lower(trim(region_filter)))
    AND c.name ILIKE '%' || trim(search_term) || '%'
  ORDER BY (lower(c.name) = lower(trim(search_term))) DESC, c.name, c.id
  LIMIT CASE WHEN upper(country_filter) = 'IN' THEN 4 ELSE 30 END;
$$;
