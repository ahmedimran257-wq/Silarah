-- Exercises the actual member feed against temporary, synthetic signups.
-- All city, profile, photo and member writes roll back.
BEGIN;
SET LOCAL statement_timeout = '45s';
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
CREATE TEMP TABLE places(label text PRIMARY KEY, id integer NOT NULL);
INSERT INTO places VALUES
 ('capital_old', public.get_or_create_city('New Delhi','Delhi','India','IN',28.61390,77.20900)),
 ('capital_new', public.get_or_create_city('New Delhi (28.62137, 77.21480)','Delhi','India','IN',28.62137,77.21480)),
 ('village_a', public.get_or_create_city('Anantapur (Vikarabad)','Telangana','India','IN',17.11155,77.74319)),
 ('village_b', public.get_or_create_city('Anantapur (Mahbubnagar)','Telangana','India','IN',16.78167,77.79860)),
 ('mysore', public.get_or_create_city('Mysore','Karnataka','India','IN',12.29791,76.63925)),
 ('mysuru', public.get_or_create_city('Mysuru (12.30518, 76.65536)','Karnataka','India','IN',12.30518,76.65536)),
 ('nagpur_core', public.get_or_create_city('Nagpur (21.14631, 79.08491)','Maharashtra','India','IN',21.14631,79.08491)),
 ('nagpur_other', public.get_or_create_city('Nagpur (20.02813, 79.24879)','Maharashtra','India','IN',20.02813,79.24879)),
 ('kurnool_a', public.get_or_create_city('Kurnool','Andhra Pradesh','India','IN',15.82887,78.03602)),
 ('kurnool_b', public.get_or_create_city('Kurnool (M Corp. + OG)','Andhra Pradesh','India','IN',15.82079,78.04897)),
 ('kurnool_osm', public.get_or_create_city('Kurnool (OSM city)','Andhra Pradesh','India','IN',15.83093,78.04254)),
 ('kurnool_sbm', public.get_or_create_city('Kurnool (municipality)','Andhra Pradesh','India','IN',15.79903,78.02325)),
 ('khagaria_a', public.get_or_create_city('Khagaria','Bihar','India','IN',25.50220,86.46708)),
 ('khagaria_b', public.get_or_create_city('Khagaria (Nagar Parishad)','Bihar','India','IN',25.50677,86.46975)),
 ('hyd_a', public.get_or_create_city('Hyderabad (tested city node)','Telangana','India','IN',17.36059,78.47406)),
 ('hyd_b', public.get_or_create_city('GHMC (M Corp. + OG)','Telangana','India','IN',17.38156,78.44885)),
 ('hyd_village', public.get_or_create_city('Hyderabad (Zahirabad, Sangareddy)','Telangana','India','IN',17.67205,77.58063)),
 ('nearby_namesake', public.get_or_create_city('Anantapur (synthetic nearby homonym)','Telangana','India','IN',17.11200,77.74400)),
 ('capital_outside', public.get_or_create_city('New Delhi (outside municipal boundary)','Delhi','India','IN',28.7900,77.0300)),
 ('inner_locality', public.get_or_create_city('Independent locality (district)','Delhi','India','IN',28.61390,77.20900));

DO $$
DECLARE a integer; b integer;
BEGIN
  SELECT id INTO STRICT a FROM places WHERE label='capital_old';
  SELECT id INTO STRICT b FROM places WHERE label='capital_new';
  IF a=b OR NOT (b=ANY(private.matching_city_ids(a)) AND a=ANY(private.matching_city_ids(b))) THEN
    RAISE EXCEPTION 'Distinct directory entries must recognize the same municipality in both directions';
  END IF;
  IF EXISTS (SELECT FROM places WHERE label IN ('capital_outside','inner_locality')
             AND id=ANY(private.matching_city_ids(a))) THEN
    RAISE EXCEPTION 'A name alone or a point alone must not match';
  END IF;
  SELECT id INTO STRICT a FROM places WHERE label='village_a';
  SELECT id INTO STRICT b FROM places WHERE label='village_b';
  IF a=b OR b=ANY(private.matching_city_ids(a)) OR a=ANY(private.matching_city_ids(b)) THEN
    RAISE EXCEPTION 'Separate Anantapur villages in Telangana must not match';
  END IF;
  IF (SELECT id FROM places WHERE label='nearby_namesake')=ANY(private.matching_city_ids(a)) THEN
    RAISE EXCEPTION 'Similar spelling and proximity must not establish municipal identity';
  END IF;
  SELECT id INTO STRICT a FROM places WHERE label='mysore';
  SELECT id INTO STRICT b FROM places WHERE label='mysuru';
  IF NOT (a=ANY(private.matching_city_ids(b)) AND b=ANY(private.matching_city_ids(a))) THEN
    RAISE EXCEPTION 'Verified old and current Mysuru names must match';
  END IF;
  SELECT id INTO STRICT a FROM places WHERE label='nagpur_core';
  SELECT id INTO STRICT b FROM places WHERE label='nagpur_other';
  IF b=ANY(private.matching_city_ids(a)) THEN RAISE EXCEPTION 'Outlying Nagpur namesake matched the city'; END IF;
  IF (SELECT count(*) FROM public.search_cities('Kurnool','IN','Andhra Pradesh') s
      WHERE s.id=ANY(private.matching_city_ids((SELECT id FROM places WHERE label='kurnool_b')))) <> 1 THEN
    RAISE EXCEPTION 'Verified Kurnool aliases must contribute one cache suggestion';
  END IF;
  IF (SELECT count(*) FROM public.search_cities('Anantapur','IN','Telangana') s
      JOIN places p ON p.id=s.id WHERE p.label IN ('village_a','village_b')) <> 2 THEN
    RAISE EXCEPTION 'Distinct villages must both be selectable';
  END IF;
END $$;

CREATE TEMP TABLE members AS
  SELECT label, id AS city_id, gen_random_uuid() AS uid, gen_random_uuid() AS pid,
         'female'::text AS gender FROM places WHERE label IN ('capital_old','capital_new','village_a','village_b',
    'kurnool_a','kurnool_b','kurnool_osm','kurnool_sbm','khagaria_a','khagaria_b','hyd_a','hyd_b','hyd_village')
  UNION ALL SELECT 'viewer', id, gen_random_uuid(), gen_random_uuid(), 'male'
    FROM places WHERE label='capital_old';
INSERT INTO auth.users(id,role,aud) SELECT uid,'authenticated','authenticated' FROM members;
INSERT INTO public.users(id,gender,country_code,onboarding_completed,subscription_status,subscription_expires_at)
  SELECT uid,gender,'IN',true,CASE WHEN label='viewer' THEN 'active' ELSE 'none' END,
         CASE WHEN label='viewer' THEN now()+interval '1 hour' END FROM members;
SELECT set_config('silarah.allow_location_mutation','yes',true);
INSERT INTO public.profiles(id,user_id,first_name,last_name,date_of_birth,gender,city_id,country_code,
                            location,community,visibility,onboarding_completed,approved_at,last_active_at)
  SELECT m.pid,m.uid,'Locality','Fixture','1998-01-01',m.gender,c.id,'IN',
         public.ST_SetSRID(public.ST_MakePoint(c.longitude::float8,c.latitude::float8),4326)::public.geography,
         'MunicipalMatchFixture','visible',true,now(),now() FROM members m JOIN public.cities c ON c.id=m.city_id;
INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
  SELECT pid,uid||'/test.jpg',0,'active',true,true,'approved' FROM members;
GRANT SELECT ON members,places TO authenticated;
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',uid,'role','authenticated')::text,true),
       set_config('request.jwt.claim.sub',uid::text,true),set_config('request.jwt.claim.role','authenticated',true)
  FROM members WHERE label='viewer';
SET LOCAL ROLE authenticated;
CREATE FUNCTION pg_temp.selected_members(filters jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT coalesce(array_agg(m.label ORDER BY m.label), ARRAY[]::text[])
    FROM jsonb_array_elements(public.get_discovery_feed_page(auth.uid(),NULL,NULL,20,
      jsonb_build_object('community','MunicipalMatchFixture') || filters,false)->'rows') card
    LEFT JOIN members m ON m.uid=(card->>'user_id')::uuid;
$$;
DO $$
DECLARE
  place record;
  expected text[];
BEGIN
  FOR place IN SELECT * FROM places WHERE label IN ('capital_old','capital_new','village_a','village_b',
    'kurnool_a','kurnool_b','kurnool_osm','kurnool_sbm','khagaria_a','khagaria_b','hyd_a','hyd_b','hyd_village') LOOP
    expected := CASE WHEN place.label LIKE 'capital%' THEN ARRAY['capital_new','capital_old']
      WHEN place.label LIKE 'kurnool_%' THEN ARRAY['kurnool_a','kurnool_b','kurnool_osm','kurnool_sbm']
      WHEN place.label IN ('khagaria_a','khagaria_b') THEN ARRAY['khagaria_a','khagaria_b']
      WHEN place.label IN ('hyd_a','hyd_b') THEN ARRAY['hyd_a','hyd_b']
      ELSE ARRAY[place.label] END;
    PERFORM public.save_my_profile_bundle_with_location('{}','{}',place.id,'IN',NULL);
    IF pg_temp.selected_members('{"location_scope":"same_city"}') IS DISTINCT FROM expected THEN
      RAISE EXCEPTION 'Wrong Same City results for %',place.label;
    END IF;
    IF pg_temp.selected_members(jsonb_build_object('city_id',place.id::text)) IS DISTINCT FROM expected THEN
      RAISE EXCEPTION 'Wrong selected-city results for %',place.label;
    END IF;
    IF place.label LIKE 'kurnool_%' AND
       pg_temp.selected_members('{"location_scope":"radius","max_distance_km":25}') IS DISTINCT FROM expected THEN
      RAISE EXCEPTION 'Wrong 25 km results for %',place.label;
    END IF;
    IF place.label='hyd_village' AND pg_temp.selected_members('{"location_scope":"same_region"}')
       IS DISTINCT FROM ARRAY['hyd_a','hyd_b','hyd_village','village_a','village_b'] THEN
      RAISE EXCEPTION 'Same state must include the Telangana city and villages';
    END IF;
  END LOOP;
END $$;
SELECT '1..1';
SELECT 'ok 1 - municipal identity and both discovery filters';
ROLLBACK;
