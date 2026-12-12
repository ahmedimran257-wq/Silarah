BEGIN;
SET LOCAL statement_timeout = '45s';

SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
CREATE TEMP TABLE qa_cities AS SELECT
  public.get_or_create_city('QA Saved Village', 'Telangana', 'India', 'IN', 17.31, 78.42) AS home,
  public.get_or_create_city('QA Other Village', 'Telangana', 'India', 'IN', 17.52, 78.63) AS other;

CREATE TEMP TABLE qa_members AS
  SELECT gen_random_uuid() AS uid, scenario
  FROM (VALUES ('missing'), ('complete'), ('different selection'), ('unfinished')) s(scenario);
INSERT INTO auth.users(id, role, aud) SELECT uid, 'authenticated', 'authenticated' FROM qa_members;
INSERT INTO public.users(id, gender, country_code, onboarding_city_id,
                         onboarding_city_name, onboarding_state_name, onboarding_lat, onboarding_lng)
  SELECT uid, 'female', 'IN', CASE WHEN scenario = 'different selection' THEN other ELSE home END,
         CASE WHEN scenario = 'complete' THEN 'Saved label' END,
         CASE WHEN scenario = 'complete' THEN 'Telangana' END,
         CASE WHEN scenario = 'complete' THEN 17.30 END,
         CASE WHEN scenario = 'complete' THEN 78.41 END
  FROM qa_members CROSS JOIN qa_cities;
INSERT INTO public.profiles(user_id, first_name, last_name, gender, date_of_birth,
                            country_code, city_id, onboarding_completed)
  SELECT uid, 'Saved', 'Fixture', 'female', DATE '1996-01-01', 'IN', home, scenario <> 'unfinished'
  FROM qa_members CROSS JOIN qa_cities;

DO $test$
DECLARE
  repair text;
  changed integer;
BEGIN
  SELECT statements[1] INTO STRICT repair FROM supabase_migrations.schema_migrations WHERE version = '361';
  EXECUTE repair;
  IF NOT EXISTS (SELECT FROM public.users u JOIN qa_members m ON m.uid = u.id
      WHERE m.scenario = 'missing' AND u.onboarding_city_name = 'QA Saved Village'
        AND u.onboarding_state_name = 'Telangana' AND u.onboarding_lat = 17.31 AND u.onboarding_lng = 78.42) THEN
    RAISE EXCEPTION 'Saved village details were not restored';
  END IF;
  IF NOT EXISTS (SELECT FROM public.users u JOIN qa_members m ON m.uid = u.id
      WHERE m.scenario = 'complete' AND u.onboarding_city_name = 'Saved label'
        AND u.onboarding_lat = 17.30 AND u.onboarding_lng = 78.41) THEN
    RAISE EXCEPTION 'Complete saved location was overwritten';
  END IF;
  IF EXISTS (SELECT FROM public.users u JOIN qa_members m ON m.uid = u.id CROSS JOIN qa_cities c
      WHERE m.scenario IN ('unfinished', 'different selection')
        AND (u.onboarding_city_name IS NOT NULL OR u.onboarding_lat IS NOT NULL
             OR (m.scenario = 'different selection' AND u.onboarding_city_id IS DISTINCT FROM c.other))) THEN
    RAISE EXCEPTION 'Unfinished signup or different saved selection was modified';
  END IF;
  EXECUTE repair;
  GET DIAGNOSTICS changed = ROW_COUNT;
  IF changed <> 0 THEN RAISE EXCEPTION 'Reapplying the repair modified an account'; END IF;
END $test$;

SELECT '1..1';
SELECT 'ok 1 - recover missing saved city details without changing complete, conflicting, or unfinished locations';
ROLLBACK;
