-- Silarah — store only approximate device location
--
-- US state privacy laws treat a location that identifies a person within a
-- 1,750-foot (533 m) radius as "precise geolocation", which is sensitive data
-- requiring opt-in consent. Three-decimal rounding (~110 m) met that
-- definition. Distance filters start at 25 km, so snapping to a 0.02° grid
-- (~2.2 km north-south) keeps discovery accurate while the stored point no
-- longer locates anyone within 533 m. Existing device points are re-snapped.

DO $migration$
DECLARE v_original text; v_updated text;
BEGIN
  SELECT replace(pg_get_functiondef(
    'public.update_discovery_location(double precision,double precision)'::regprocedure
  ), E'\r\n', E'\n') INTO v_original;
  IF position('round(p_latitude::numeric, 3)' IN v_original) = 0
    OR position('round(p_longitude::numeric, 3)' IN v_original) = 0 THEN
    RAISE EXCEPTION 'discovery_location_anchor_missing';
  END IF;
  v_updated := replace(v_original, 'round(p_latitude::numeric, 3)',
    'round(p_latitude::numeric / 0.02) * 0.02');
  v_updated := replace(v_updated, 'round(p_longitude::numeric, 3)',
    'round(p_longitude::numeric / 0.02) * 0.02');
  EXECUTE v_updated;
END;
$migration$;

UPDATE public.profiles
SET location = ST_SetSRID(ST_MakePoint(
      round(ST_X(location::geometry)::numeric / 0.02) * 0.02,
      round(ST_Y(location::geometry)::numeric / 0.02) * 0.02
    ), 4326)::geography
WHERE location_source = 'device_coarse'
  AND location IS NOT NULL;

COMMENT ON FUNCTION public.update_discovery_location(double precision, double precision) IS
  'Stores an approximate (0.02° grid, ~2 km) radius-search origin; never precise geolocation.';
