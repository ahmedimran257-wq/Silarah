-- Phase 1. Filter use is independent of plan. Preserve the existing feed,
-- authentication checks, location validation, visibility and per-day quota.
-- Keep the tier truthful for older clients which still request this RPC.
DO $migration$
DECLARE
  access_rpc regprocedure := 'public.get_discovery_filter_access()';
  feed regprocedure := 'public.get_discovery_feed(uuid,double precision,uuid,integer,jsonb)';
  inventory regprocedure := 'public.record_discovery_inventory(jsonb,boolean,boolean)';
  definition text;
  radius_gate text := $gate$IF v_location_scope <> 'global'
      AND NOT (v_viewer_country IS NOT DISTINCT FROM 'IN'
               AND v_location_scope IN ('same_country', 'same_region', 'same_city'))
      AND NOT public.has_active_premium(p_viewer_id) THEN
    RAISE EXCEPTION 'premium_filter_required'
      USING ERRCODE = 'P0001',
            DETAIL = json_build_object(
              'feature', 'location_filters',
              'location_scope', v_location_scope
            )::text;
  END IF;$gate$;
  old_recent text := $old$AND (coalesce((p_filters->>'active_recently')::boolean, false) IS FALSE
        OR dp.last_active_at >= now() - interval '14 days')$old$;
  filter_key text := $key$'active_recently',$key$;
BEGIN
  definition := replace(pg_get_functiondef(access_rpc), E'\r\n', E'\n');
  IF strpos(definition, E'RETURN QUERY SELECT\n    v_allowed,') = 0 THEN
    RAISE EXCEPTION 'Unexpected discovery access RPC';
  END IF;
  EXECUTE replace(definition, E'RETURN QUERY SELECT\n    v_allowed,',
                               E'RETURN QUERY SELECT\n    true,');

  definition := replace(pg_get_functiondef(feed), E'\r\n', E'\n');
  IF strpos(definition, radius_gate) = 0 OR strpos(definition, old_recent) = 0 THEN
    RAISE EXCEPTION 'Unexpected discovery radius or recency condition';
  END IF;
  definition := replace(definition, radius_gate, '');
  -- Old active_recently=true presets retain the original 14-day window.
  -- Filter before ranking/pagination. Profile creation is stable across edits,
  -- reapproval and pause/resume. Never expose either timestamp to callers.
  EXECUTE replace(definition, old_recent, $new$AND (
        CASE WHEN p_filters->>'active_days' IS NOT NULL THEN
          candidate_profile.last_active_at BETWEEN now() - (p_filters->>'active_days')::integer * interval '24 hours' AND now()
        WHEN coalesce((p_filters->>'active_recently')::boolean, false) THEN
          candidate_profile.last_active_at BETWEEN now() - interval '336 hours' AND now()
        ELSE true END)
      AND (p_filters->>'joined_days' IS NULL OR
        candidate_profile.created_at BETWEEN now() - (p_filters->>'joined_days')::integer * interval '24 hours' AND now())$new$);

  definition := replace(pg_get_functiondef(inventory), E'\r\n', E'\n');
  IF strpos(definition, filter_key) = 0 THEN
    RAISE EXCEPTION 'Unexpected discovery inventory allowlist';
  END IF;
  EXECUTE replace(definition, filter_key, $keys$'active_recently', 'active_days', 'joined_days',$keys$);
END;
$migration$;

-- Retain the guard signature for the feed and saved notification searches.
CREATE OR REPLACE FUNCTION private.assert_discovery_filter_entitlement(p_user_id uuid, p_filters jsonb)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $guard$
DECLARE
  v_trust_filter text := nullif(lower(trim(p_filters->>'trust_filter')), '');
  v_state_name text := nullif(trim(p_filters->>'state_name'), '');
  v_city_id_text text := nullif(trim(p_filters->>'city_id'), '');
  v_city_id integer;
BEGIN
  IF v_trust_filter IS NOT NULL
    AND v_trust_filter NOT IN ('photo', 'phone', 'both', 'guardian') THEN
    RAISE EXCEPTION 'invalid_trust_filter' USING ERRCODE = '22023';
  END IF;
  IF v_state_name IS NOT NULL THEN
    IF char_length(v_state_name) > 100 OR NOT EXISTS (
      SELECT 1 FROM public.regions r
      WHERE r.country_code = 'IN' AND lower(r.name) = lower(v_state_name)
    ) THEN
      RAISE EXCEPTION 'invalid_state_filter' USING ERRCODE = '22023';
    END IF;
  END IF;
  IF v_city_id_text IS NOT NULL THEN
    IF v_city_id_text !~ '^[0-9]+$' THEN
      RAISE EXCEPTION 'invalid_city_filter' USING ERRCODE = '22023';
    END IF;
    v_city_id := v_city_id_text::integer;
    IF NOT EXISTS (
      SELECT 1
      FROM public.cities c
      JOIN public.regions r ON r.id = c.region_id
      WHERE c.id = v_city_id
        AND r.country_code = 'IN'
        AND (v_state_name IS NULL OR lower(r.name) = lower(v_state_name))
    ) THEN
      RAISE EXCEPTION 'invalid_city_filter' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF (p_filters->>'active_days') NOT IN ('7','14','30')
     OR (p_filters->>'joined_days') NOT IN ('7','30') THEN
    RAISE EXCEPTION 'invalid_discovery_window' USING ERRCODE = '22023';
  END IF;
END;
$guard$;
REVOKE ALL ON FUNCTION private.assert_discovery_filter_entitlement(uuid,jsonb) FROM PUBLIC, anon, authenticated;
