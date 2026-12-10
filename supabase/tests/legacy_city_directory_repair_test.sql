-- Re-run the data migration over legacy records in a rolled-back transaction.
BEGIN;
SET LOCAL statement_timeout = '45s';
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
-- Reserve the exact historical names for synthetic rows on populated staging.
UPDATE public.cities c SET name = 'QA existing city ' || c.id
  FROM public.regions r WHERE r.id = c.region_id AND r.country_code = 'IN'
   AND (r.name, c.name) IN (('Andhra Pradesh','Kurnool'),('Bihar','Khagaria'));
CREATE TEMP TABLE legacy_places AS SELECT
  public.get_or_create_city('Kurnool','Andhra Pradesh','India','IN',15.547880,77.554259) AS kurnool,
  public.get_or_create_city('Khagaria','Bihar','India','IN',25.493051,86.698226) AS khagaria,
  public.get_or_create_city('Kurnool (directory)','Andhra Pradesh','India','IN',15.83093,78.04254) AS directory;
CREATE TEMP TABLE qa_accounts AS
  SELECT gen_random_uuid() AS uid, source FROM (VALUES ('city'),('device_coarse')) AS v(source);
INSERT INTO auth.users(id,role,aud) SELECT uid,'authenticated','authenticated' FROM qa_accounts;
INSERT INTO public.users(id,gender,country_code,onboarding_city_id,onboarding_lat,onboarding_lng)
  SELECT uid,'male','IN',kurnool,15.547880,77.554259 FROM qa_accounts CROSS JOIN legacy_places;
INSERT INTO public.profiles(user_id,first_name,last_name,gender,date_of_birth,country_code,city_id)
  SELECT uid,'Location','Fixture','male','1996-01-01','IN',kurnool FROM qa_accounts CROSS JOIN legacy_places;
SELECT set_config('silarah.allow_location_mutation','yes',true);
UPDATE public.profiles SET location=public.ST_SetSRID(public.ST_MakePoint(78.123,15.456),4326)::public.geography,
  location_source='device_coarse' WHERE user_id=(SELECT uid FROM qa_accounts WHERE source='device_coarse');

-- The CLI test runner mounts the test directory separately. Replay the
-- installed statements so this checks the migration actually applied.
DO $replay$
DECLARE
  installed text[];
  statement text;
BEGIN
  SELECT statements INTO STRICT installed FROM supabase_migrations.schema_migrations WHERE version='358';
  IF coalesce(cardinality(installed),0) = 0 THEN RAISE EXCEPTION 'Missing migration 358 statements'; END IF;
  FOREACH statement IN ARRAY installed LOOP
    EXECUTE statement;
  END LOOP;
END $replay$;

DO $$
BEGIN
  IF NOT EXISTS (SELECT FROM legacy_places l JOIN public.cities c ON c.id=l.kurnool
      WHERE c.latitude=15.82887 AND c.longitude=78.03602 AND c.matching_town_code=803002
        AND l.directory=ANY(private.matching_city_ids(l.kurnool))
        AND l.kurnool=ANY(private.matching_city_ids(l.directory))) THEN
    RAISE EXCEPTION 'Old Kurnool selection or saved filter lost its municipality';
  END IF;
  IF NOT EXISTS (SELECT FROM legacy_places l JOIN public.cities c ON c.id=l.khagaria
      WHERE c.latitude=25.50220 AND c.longitude=86.46708 AND c.matching_town_code=801349) THEN
    RAISE EXCEPTION 'Khagaria was not repaired';
  END IF;
  IF (SELECT count(*) FROM qa_accounts a JOIN public.users u ON u.id=a.uid
       WHERE u.onboarding_city_id=(SELECT kurnool FROM legacy_places)
         AND u.onboarding_lat=15.82887 AND u.onboarding_lng=78.03602) <> 2 THEN
    RAISE EXCEPTION 'Onboarding resume restored a stale location';
  END IF;
  IF (SELECT count(*) FROM qa_accounts a JOIN public.profiles p ON p.user_id=a.uid
       WHERE p.city_id=(SELECT kurnool FROM legacy_places) AND p.location_source=a.source
         AND public.ST_Equals(p.location::public.geometry,public.ST_SetSRID(
           CASE a.source WHEN 'city' THEN public.ST_MakePoint(78.03602,15.82887)
           ELSE public.ST_MakePoint(78.123,15.456) END,4326))) <> 2 THEN
    RAISE EXCEPTION 'City-based radius must move and device-based radius must stay put';
  END IF;
END $$;
SELECT '1..1';
SELECT 'ok 1 - district centroids repaired without moving device locations or breaking saved IDs';
ROLLBACK;
