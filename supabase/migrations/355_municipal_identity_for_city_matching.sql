-- Keep every member's selected city and coordinates. Group records only when
-- their name and point identify one official municipality in the same region.
CREATE TABLE private.india_municipal_areas (
  town_code integer NOT NULL,
  names text[] NOT NULL,
  boundary public.geometry(Geometry,4326) NOT NULL
);
CREATE INDEX india_municipal_area_bounds ON private.india_municipal_areas USING gist(boundary);
REVOKE ALL ON private.india_municipal_areas FROM PUBLIC, anon, authenticated, service_role;

ALTER TABLE public.cities ADD COLUMN matching_town_code integer;
CREATE INDEX cities_region_matching_town ON public.cities(region_id, matching_town_code)
  WHERE matching_town_code IS NOT NULL;

CREATE FUNCTION private.set_city_matching_town()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  point public.geometry;
  locality text := lower(btrim(split_part(NEW.name, ' (', 1)));
BEGIN
  NEW.matching_town_code := NULL;
  IF NEW.longitude IS NULL OR NEW.latitude IS NULL OR NOT EXISTS (
    SELECT FROM public.regions WHERE id = NEW.region_id AND country_code = 'IN'
  ) THEN RETURN NEW; END IF;
  point := public.ST_SetSRID(public.ST_MakePoint(NEW.longitude::float8, NEW.latitude::float8),4326);
  SELECT CASE WHEN min(a.town_code) = max(a.town_code) THEN min(a.town_code) END
    INTO NEW.matching_town_code
    FROM private.india_municipal_areas a
   WHERE locality = ANY(a.names) AND public.ST_Covers(a.boundary, point);
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.set_city_matching_town() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER city_matching_town
BEFORE INSERT OR UPDATE OF name, region_id, longitude, latitude, matching_town_code ON public.cities
FOR EACH ROW EXECUTE FUNCTION private.set_city_matching_town();

-- Compute one small list per filter or viewer, never a spatial join per
-- candidate. A village or a city without boundary evidence matches itself.
CREATE FUNCTION private.matching_city_ids(selected_id integer)
RETURNS integer[] LANGUAGE sql STABLE STRICT SECURITY INVOKER SET search_path = '' AS $$
  SELECT ARRAY(
    SELECT selected_id
    UNION ALL
    SELECT other.id FROM public.cities chosen
    JOIN public.cities other ON other.region_id = chosen.region_id
      AND other.matching_town_code = chosen.matching_town_code
    WHERE chosen.id = selected_id AND other.id <> selected_id
  );
$$;
REVOKE ALL ON FUNCTION private.matching_city_ids(integer) FROM PUBLIC, anon, authenticated, service_role;

-- Change only city comparisons in the current, access-controlled feed.
-- Fail the migration if an expected predicate has drifted.
DO $migration$
DECLARE
  feed text := replace(pg_get_functiondef(
    'public.get_discovery_feed(uuid,double precision,uuid,integer,jsonb)'::regprocedure), E'\r\n', E'\n');
  before_text text;
  after_text text;
BEGIN
  FOR before_text, after_text IN SELECT * FROM (VALUES
    ('  v_viewer_region_id integer;', E'  v_viewer_region_id integer;\n  v_viewer_city_ids integer[];\n  v_filter_city_ids integer[];'),
    ('  IF v_viewer_profile_id IS NULL THEN', $sql$  v_viewer_city_ids := private.matching_city_ids(v_viewer_city_id);
  IF nullif(trim(p_filters->>'city_id'), '') IS NOT NULL THEN
    -- The existing entitlement preflight also validates the city ID.
    v_filter_city_ids := private.matching_city_ids((p_filters->>'city_id')::integer);
  END IF;
  IF v_viewer_profile_id IS NULL THEN$sql$),
    ($sql$(nullif(trim(p_filters->>'city_id'), '') IS NULL
        OR candidate_profile.city_id = CASE
          WHEN trim(p_filters->>'city_id') ~ '^[0-9]+$'
            THEN trim(p_filters->>'city_id')::integer
          ELSE -1
        END)$sql$,
     '(v_filter_city_ids IS NULL OR candidate_profile.city_id = ANY(v_filter_city_ids))'),
    ('dp.city_id = v_viewer_city_id', 'dp.city_id = ANY(v_viewer_city_ids)'),
    ('e.city_id = v_viewer_city_id', 'e.city_id = ANY(v_viewer_city_ids)')
  ) changes(old_predicate, new_predicate)
  LOOP
    IF strpos(feed, before_text) = 0 THEN RAISE EXCEPTION 'City feed predicate missing: %', before_text; END IF;
    feed := replace(feed, before_text, after_text);
  END LOOP;
  EXECUTE feed;
END $migration$;
