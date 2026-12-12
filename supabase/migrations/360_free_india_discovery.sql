-- Validate locality IDs and state/city pairs as before. Named Indian
-- localities and home-relative Indian scopes are now free.
DO $migration$
DECLARE
  entitlement regprocedure := 'private.assert_discovery_filter_entitlement(uuid,jsonb)';
  feed regprocedure := 'public.get_discovery_feed(uuid,double precision,uuid,integer,jsonb)';
  definition text;
  old text := $old$  IF v_state_name IS NOT NULL OR v_city_id IS NOT NULL THEN
    v_features := array_append(v_features, 'india_location');
  END IF;
$old$;
  gate text := $gate$IF v_location_scope <> 'global'
      AND NOT public.has_active_premium(p_viewer_id) THEN$gate$;
  old_cap text := $cap$    ORDER BY (candidate_profile.is_boosted IS TRUE
              AND candidate_profile.boost_expires_at > now()) DESC,
      coalesce(dp.rank_score, 0.0) DESC, dp.profile_id DESC
    LIMIT 300
$cap$;
BEGIN
  definition := replace(pg_get_functiondef(entitlement), E'\r\n', E'\n');
  IF strpos(definition, old) = 0 THEN RAISE EXCEPTION 'unexpected locality guard'; END IF;
  EXECUTE replace(definition, old, '');

  definition := replace(pg_get_functiondef(feed), E'\r\n', E'\n');
  IF strpos(definition, gate) = 0 OR strpos(definition, old_cap) = 0 THEN
    RAISE EXCEPTION 'unexpected feed definition';
  END IF;
  -- Apply the existing ranking and keyset cursor to every eligible card.
  -- The daily-view budget and per-page limit are still enforced downstream.
  definition := replace(definition, old_cap, '');
  EXECUTE replace(definition, gate, $new$IF v_location_scope <> 'global'
      AND NOT (v_viewer_country IS NOT DISTINCT FROM 'IN'
               AND v_location_scope IN ('same_country', 'same_region', 'same_city'))
      AND NOT public.has_active_premium(p_viewer_id) THEN$new$);
END;
$migration$;

-- A passive nationwide refresh must not overwrite a narrower saved digest.
-- The old two-argument API remains available to installed clients.
DO $migration$
DECLARE
  signature regprocedure := 'public.record_discovery_inventory(jsonb,boolean)';
  definition text := replace(pg_get_functiondef(signature), E'\r\n', E'\n');
  args text := 'p_filters jsonb, p_has_profiles boolean';
  tail text := 'updated_at = EXCLUDED.updated_at;';
BEGIN
  IF strpos(definition, args) = 0 OR strpos(definition, tail) = 0 THEN
    RAISE EXCEPTION 'unexpected inventory function';
  END IF;
  definition := replace(definition, args, args || ', p_explicit_search boolean');
  EXECUTE replace(definition, tail, 'updated_at = EXCLUDED.updated_at
    WHERE p_explicit_search OR discovery_notification_state.filters = EXCLUDED.filters;');
END;
$migration$;
REVOKE ALL ON FUNCTION public.record_discovery_inventory(jsonb,boolean,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_discovery_inventory(jsonb,boolean,boolean) TO authenticated;
CREATE OR REPLACE FUNCTION public.record_discovery_inventory(p_filters jsonb, p_has_profiles boolean)
RETURNS void LANGUAGE sql SECURITY INVOKER SET search_path = ''
AS $$ SELECT public.record_discovery_inventory(p_filters, p_has_profiles, true) $$;
