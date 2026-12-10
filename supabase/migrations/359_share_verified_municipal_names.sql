-- SBM and LGD can map different parts of the same Census municipality.
-- Every part recognizes its town's verified names, including Hyderabad/GHMC.
WITH town_names AS (
  SELECT a.town_code, array_agg(DISTINCT n.name ORDER BY n.name) AS names
    FROM private.india_municipal_areas a
    CROSS JOIN LATERAL unnest(a.names) AS n(name)
   GROUP BY a.town_code
)
UPDATE private.india_municipal_areas a SET names = t.names
  FROM town_names t WHERE t.town_code = a.town_code AND a.names <> t.names;

DO $backfill$
BEGIN
  LOCK TABLE public.cities IN SHARE ROW EXCLUSIVE MODE;
  UPDATE public.cities c SET name = c.name FROM public.regions r
   WHERE r.id = c.region_id AND r.country_code = 'IN';
  UPDATE private.discovery_catalog_revision
     SET revision = revision + 1, changed_at = now() WHERE singleton;
END $backfill$;
