-- Some historic city records use the country as a placeholder region.
-- Keep their IDs valid, but do not offer India in the optional state picker.
CREATE OR REPLACE FUNCTION public.search_regions(search_term text, country_filter text)
RETURNS TABLE(id int, name text, country_code text, country text)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $$
  SELECT r.id, r.name::text, r.country_code::text, co.name::text
  FROM public.regions r
  JOIN public.countries co ON co.iso_code = r.country_code
  WHERE r.country_code = upper(country_filter)
    AND (r.country_code <> 'IN' OR lower(r.name) <> 'india')
    AND r.name ILIKE '%' || trim(search_term) || '%'
  ORDER BY r.name LIMIT 30;
$$;
