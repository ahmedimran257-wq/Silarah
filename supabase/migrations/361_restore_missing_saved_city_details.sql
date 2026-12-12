-- Older completed profiles can have a directory city but no location details
-- for Edit Profile. Current signup and profile saves already write both.
UPDATE public.users AS u
SET onboarding_city_id = c.id,
    onboarding_city_name = CASE WHEN NULLIF(btrim(u.onboarding_city_name), '') IS NULL
                                THEN c.name ELSE u.onboarding_city_name END,
    onboarding_state_name = CASE WHEN NULLIF(btrim(u.onboarding_state_name), '') IS NULL
                                 THEN r.name ELSE u.onboarding_state_name END,
    onboarding_lat = CASE WHEN u.onboarding_lat IS NULL OR u.onboarding_lng IS NULL
                          THEN c.latitude ELSE u.onboarding_lat END,
    onboarding_lng = CASE WHEN u.onboarding_lat IS NULL OR u.onboarding_lng IS NULL
                          THEN c.longitude ELSE u.onboarding_lng END
FROM public.profiles AS p
JOIN public.cities AS c ON c.id = p.city_id
JOIN public.regions AS r ON r.id = c.region_id
WHERE u.id = p.user_id AND p.onboarding_completed
  AND r.country_code = 'IN' AND p.country_code = r.country_code
  AND (u.country_code IS NULL OR u.country_code = r.country_code)
  AND (u.onboarding_city_id IS NULL OR u.onboarding_city_id = c.id)
  AND c.latitude IS NOT NULL AND c.longitude IS NOT NULL
  AND (u.onboarding_city_id IS NULL
       OR NULLIF(btrim(u.onboarding_city_name), '') IS NULL
       OR NULLIF(btrim(u.onboarding_state_name), '') IS NULL
       OR u.onboarding_lat IS NULL OR u.onboarding_lng IS NULL);
