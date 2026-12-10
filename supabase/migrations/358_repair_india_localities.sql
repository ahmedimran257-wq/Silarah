-- Repair public directory entries that came from a district search result.
-- Match the original name, state AND point. A namesake village elsewhere
-- retains its own ID, coordinates and matches. Existing selections keep IDs.
-- Photon/OSM district relations 2022277 and 1960223 supplied the old points.
-- The replacements are populated-place GeoNames records 1265491 and 1267189.
DO $repair$
DECLARE
  city record;
BEGIN
  -- Finish in-flight lookups before changing their city-derived snapshots.
  LOCK TABLE public.cities IN ACCESS EXCLUSIVE MODE;
  PERFORM set_config('silarah.allow_location_mutation', 'yes', true);
  FOR city IN
    UPDATE public.cities c
       SET latitude = fix.lat, longitude = fix.lng
      FROM public.regions r, (VALUES
        ('Andhra Pradesh', 'Kurnool', 15.547880, 77.554259, 15.82887, 78.03602),
        ('Bihar', 'Khagaria', 25.493051, 86.698226, 25.50220, 86.46708)
      ) AS fix(state, name, old_lat, old_lng, lat, lng)
     WHERE r.id = c.region_id AND r.country_code = 'IN' AND r.name = fix.state
       AND c.name = fix.name AND c.latitude = fix.old_lat AND c.longitude = fix.old_lng
    RETURNING c.id, c.latitude, c.longitude
  LOOP
    UPDATE public.users
       SET onboarding_lat = city.latitude, onboarding_lng = city.longitude
     WHERE onboarding_city_id = city.id;
    UPDATE public.profiles
       SET location = public.ST_SetSRID(public.ST_MakePoint(
             city.longitude::float8, city.latitude::float8), 4326)::public.geography,
           location_updated_at = now()
     WHERE city_id = city.id AND location_source = 'city';
  END LOOP;
  UPDATE private.discovery_catalog_revision SET revision = revision + 1, changed_at = now() WHERE singleton;
END $repair$;

-- One cache suggestion per verified town. Older IDs remain valid for saved
-- filters and onboarding. Keep the four-result India budget for build 50500.
CREATE OR REPLACE FUNCTION public.search_cities(
  search_term text, country_filter text DEFAULT NULL, region_filter text DEFAULT NULL
)
RETURNS TABLE(id int, name text, state text, country text, country_code text,
              lat numeric, lng numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $$
  WITH candidates AS (
    SELECT c.id, c.name::text, r.name::text AS state, co.name::text AS country,
           r.country_code::text, c.latitude, c.longitude,
           lower(c.name) = lower(trim(search_term)) AS exact,
           row_number() OVER (
             PARTITION BY c.region_id, coalesce(c.matching_town_code, -c.id)
             ORDER BY (lower(c.name) = lower(trim(search_term))) DESC,
                      length(c.name), c.id
           ) AS priority
      FROM public.cities c JOIN public.regions r ON r.id = c.region_id
      JOIN public.countries co ON co.iso_code = r.country_code
     WHERE c.latitude IS NOT NULL AND c.longitude IS NOT NULL
       AND (country_filter IS NULL OR r.country_code = upper(country_filter))
       AND (nullif(trim(region_filter), '') IS NULL OR lower(r.name) = lower(trim(region_filter)))
       AND c.name ILIKE '%' || trim(search_term) || '%'
       AND NOT (r.country_code = 'IN' AND lower(r.name) = 'india' AND EXISTS (
         SELECT FROM public.regions state_region
         WHERE state_region.country_code = 'IN' AND lower(state_region.name) = lower(c.name)
       ))
  )
  SELECT id, name, state, country, country_code, latitude, longitude FROM candidates
   WHERE priority = 1 ORDER BY exact DESC, name, id
   LIMIT CASE WHEN upper(country_filter) = 'IN' THEN 4 ELSE 30 END;
$$;
