-- Staging only. Kept separate from production migrations.
DO $guard$ BEGIN
  IF NOT EXISTS(SELECT FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
    AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'Requires staging'; END IF;
END $guard$;

-- A passive impression is private. It never records a public visitor, grants
-- access to photos, or generates a member notification.
CREATE TABLE private.discovery_progress (
  viewer uuid NOT NULL REFERENCES public.users ON DELETE CASCADE,
  profile uuid NOT NULL REFERENCES public.profiles ON DELETE CASCADE,
  seen_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  dismissed boolean NOT NULL DEFAULT false,
  last_resurfaced_at timestamptz,
  PRIMARY KEY(viewer,profile)
);
CREATE INDEX discovery_progress_owner ON private.discovery_progress(profile);
CREATE INDEX discovery_progress_expiry ON private.discovery_progress(seen_at) WHERE NOT dismissed;
CREATE TABLE private.discovery_changes(
  profile uuid PRIMARY KEY REFERENCES public.profiles ON DELETE CASCADE,
  changed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
ALTER TABLE private.discovery_progress ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discovery_changes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.discovery_progress,private.discovery_changes FROM PUBLIC,anon,authenticated;

INSERT INTO private.discovery_progress(viewer,profile,seen_at)
 SELECT s.viewer_user_id,s.viewed_profile_id,max(s.first_viewed_at)
 FROM public.profile_view_daily_seen s JOIN public.users u ON u.id=s.viewer_user_id
 JOIN public.profiles p ON p.id=s.viewed_profile_id
 WHERE s.first_viewed_at >= now()-interval '60 days' GROUP BY 1,2;

CREATE FUNCTION private.discovery_meaningful_change() RETURNS trigger LANGUAGE plpgsql
SECURITY DEFINER SET search_path='' AS $$
DECLARE target uuid;
BEGIN
 IF TG_TABLE_NAME='photos' THEN
    IF NEW.order_index IS DISTINCT FROM 0 OR NEW.status IS DISTINCT FROM 'active'
       OR NOT (NEW.admin_approved IS TRUE AND NEW.nsfw_cleared IS TRUE) THEN RETURN NEW; END IF;
    IF TG_OP='UPDATE' AND OLD.order_index=0 AND OLD.status='active' AND OLD.admin_approved
       AND OLD.nsfw_cleared AND OLD.storage_path IS NOT DISTINCT FROM NEW.storage_path THEN RETURN NEW; END IF;
    target:=NEW.profile_id;
 ELSE
    target:=NEW.id;
 END IF;
 INSERT INTO private.discovery_changes(profile) VALUES(target)
 ON CONFLICT(profile) DO UPDATE SET changed_at=excluded.changed_at;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.discovery_meaningful_change() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER discovery_meaningful_profile AFTER UPDATE OF city_id,profession,education_level,marriage_timeline,willing_to_relocate,living_expectation,bio
 ON public.profiles FOR EACH ROW WHEN (
 (OLD.city_id,OLD.profession,OLD.education_level,OLD.marriage_timeline,OLD.willing_to_relocate,OLD.living_expectation,btrim(OLD.bio))
 IS DISTINCT FROM
 (NEW.city_id,NEW.profession,NEW.education_level,NEW.marriage_timeline,NEW.willing_to_relocate,NEW.living_expectation,btrim(NEW.bio)))
 EXECUTE FUNCTION private.discovery_meaningful_change();
CREATE TRIGGER discovery_meaningful_photo AFTER INSERT OR UPDATE OF order_index,status,admin_approved,nsfw_cleared,storage_path
 ON public.photos FOR EACH ROW EXECUTE FUNCTION private.discovery_meaningful_change();

CREATE FUNCTION private.discovery_mark(p_target uuid,p_action text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE me uuid:=private.assert_authenticated(); target uuid;
BEGIN
  IF p_target IS NULL OR me=p_target OR p_action IS NULL OR p_action NOT IN ('seen','pass','restore') THEN RETURN false; END IF;
  PERFORM private.assert_active_member(me,false);
  PERFORM private.enforce_member_feature_rate_limit('discovery_progress',me,120,60);
  IF p_action='restore' THEN
    DELETE FROM private.discovery_progress g USING public.profiles p
      WHERE g.viewer=me AND g.profile=p.id AND p.user_id=p_target AND g.dismissed;
    RETURN true;
  END IF;
  SELECT candidate.profile_id INTO target FROM public.live_discovery_pool candidate
    JOIN public.live_discovery_pool viewer ON viewer.user_id=me
    WHERE candidate.user_id=p_target AND lower(candidate.gender::text)<>lower(viewer.gender::text)
    AND private.can_access_incognito_profile(me,p_target)
    AND NOT EXISTS (SELECT FROM public.blocks WHERE (blocker_id,blocked_id) IN ((me,p_target),(p_target,me)))
    AND NOT EXISTS (SELECT FROM public.reports WHERE reporter_id=me AND reported_user_id=p_target)
    AND NOT EXISTS (SELECT FROM public.matches WHERE (user_a,user_b) IN ((me,p_target),(p_target,me)) AND status IN ('blocked','reported'));
  IF target IS NULL THEN RETURN false; END IF;
  INSERT INTO private.discovery_progress AS g(viewer,profile,dismissed) VALUES(me,target,p_action='pass')
    ON CONFLICT(viewer,profile) DO UPDATE SET seen_at=excluded.seen_at,
      last_resurfaced_at=CASE WHEN EXISTS(SELECT FROM private.discovery_changes ch
        WHERE ch.profile=g.profile AND ch.changed_at>g.seen_at) THEN excluded.seen_at ELSE g.last_resurfaced_at END,
      dismissed=g.dismissed OR excluded.dismissed
    WHERE NOT g.dismissed AND (excluded.dismissed OR g.seen_at < now()-interval '24 hours'
      OR EXISTS (SELECT FROM private.discovery_changes c WHERE c.profile=target AND c.changed_at>g.seen_at));
  RETURN true;
END $$;
CREATE FUNCTION public.record_discovery_progress(p_target uuid,p_action text DEFAULT 'seen')
RETURNS boolean LANGUAGE sql SECURITY INVOKER SET search_path='' BEGIN ATOMIC
  SELECT private.discovery_mark(p_target,p_action);
END;
REVOKE ALL ON FUNCTION private.discovery_mark(uuid,text),public.record_discovery_progress(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.discovery_mark(uuid,text),public.record_discovery_progress(uuid,text) TO authenticated;

-- Preserve the unlimited sentinel understood by already installed clients.


CREATE OR REPLACE FUNCTION public.profile_view_daily_limit(p_user_id uuid)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN auth.uid() IS NOT NULL AND p_user_id IS DISTINCT FROM auth.uid()
      THEN NULL
    ELSE 2147483647
  END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_profile_view_quota()
 RETURNS TABLE(views_today integer, daily_limit integer, remaining integer, is_limited boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_me uuid := auth.uid();
  v_limit integer;
  v_count integer;
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = 'P0001';
  END IF;

  v_limit := public.profile_view_daily_limit(v_me);

  SELECT count(*)::integer INTO v_count
  FROM public.profile_view_daily_seen
  WHERE viewer_user_id = v_me
    AND viewed_on = private.member_today(v_me);

  RETURN QUERY SELECT
    v_count,
    v_limit,
    greatest(v_limit - v_count, 0),
    v_count >= v_limit;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.record_profile_view(p_viewed_user_id uuid, p_notify_owner boolean DEFAULT false)
 RETURNS TABLE(allowed boolean, views_today integer, daily_limit integer, remaining integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_me uuid := auth.uid();
  v_viewer_profile_id uuid;
  v_viewed_profile_id uuid;
  v_limit integer;
  v_count integer;
  v_inserted boolean := false;
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = 'P0001';
  END IF;

  -- 312: banned/deleted callers are refused (account_restricted).
  PERFORM private.assert_active_member(v_me, false);

  IF p_viewed_user_id IS NULL OR p_viewed_user_id = v_me THEN
    v_limit := public.profile_view_daily_limit(v_me);
    SELECT count(*)::integer INTO v_count
    FROM public.profile_view_daily_seen seen
    WHERE seen.viewer_user_id = v_me
      AND seen.viewed_on = private.member_today(v_me);
    RETURN QUERY SELECT true, v_count, v_limit,
      greatest(v_limit - v_count, 0);
    RETURN;
  END IF;

  IF NOT private.can_access_incognito_profile(v_me, p_viewed_user_id) THEN
    RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0001';
  END IF;

  SELECT p.id INTO v_viewer_profile_id
  FROM public.profiles p
  WHERE p.user_id = v_me
  LIMIT 1;

  SELECT p.id INTO v_viewed_profile_id
  FROM public.profiles p
  WHERE p.user_id = p_viewed_user_id
  LIMIT 1;

  IF v_viewer_profile_id IS NULL OR v_viewed_profile_id IS NULL THEN
    RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.blocks b
    WHERE (b.blocker_id = v_me AND b.blocked_id = p_viewed_user_id)
       OR (b.blocker_id = p_viewed_user_id AND b.blocked_id = v_me)
  ) THEN
    RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0001';
  END IF;

  v_limit := public.profile_view_daily_limit(v_me);

  PERFORM private.enforce_member_feature_rate_limit('discovery_open',v_me,120,60);
  INSERT INTO private.discovery_progress AS g(viewer,profile)
    VALUES(v_me,v_viewed_profile_id)
    ON CONFLICT(viewer,profile) DO UPDATE SET seen_at=excluded.seen_at,
      last_resurfaced_at=CASE WHEN EXISTS(SELECT FROM private.discovery_changes ch
        WHERE ch.profile=g.profile AND ch.changed_at>g.seen_at) THEN excluded.seen_at ELSE g.last_resurfaced_at END
    WHERE NOT g.dismissed AND (g.seen_at < now()-interval '24 hours'
      OR EXISTS (SELECT FROM private.discovery_changes c WHERE c.profile=g.profile AND c.changed_at>g.seen_at));
  INSERT INTO public.profile_view_daily_seen(
    viewer_user_id, viewed_profile_id, viewed_on
  )
  VALUES (v_me, v_viewed_profile_id, private.member_today(v_me))
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_count = ROW_COUNT;
  v_inserted := v_count > 0;

  IF v_inserted THEN
    INSERT INTO public.profile_views(viewer_profile_id, viewed_profile_id)
    VALUES (v_viewer_profile_id, v_viewed_profile_id);
  END IF;

  IF coalesce(p_notify_owner, false) THEN
    BEGIN
      PERFORM private.maybe_queue_profile_view_notification(
        v_me,
        p_viewed_user_id
      );
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Profile view committed without notification enqueue: %',
        SQLERRM;
    END;
  END IF;

  SELECT count(*)::integer INTO v_count
  FROM public.profile_view_daily_seen seen
  WHERE seen.viewer_user_id = v_me
    AND seen.viewed_on = private.member_today(v_me);

  RETURN QUERY SELECT true, v_count, v_limit,
    greatest(v_limit - v_count, 0);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_discovery_feed(p_viewer_id uuid, p_cursor_score double precision DEFAULT NULL::double precision, p_cursor_id uuid DEFAULT NULL::uuid, p_page_size integer DEFAULT 20, p_filters jsonb DEFAULT '{}'::jsonb)
 RETURNS TABLE(profile_id uuid, user_id uuid, gender text, first_name text, last_name_initial text, age integer, city_name text, country_code text, sect text, deen_level text, profession text, bio text, photo_url text, photo_count integer, photo_privacy text, is_verified boolean, distance_km double precision, rank_score double precision, marriage_timeline text, height_cm integer, complexion text, mother_tongue text, smoking_habit text, community text, diet_type text, living_expectation text, quran_memorization text, religious_education text, willing_to_relocate text, previously_married text, family_type text, children_count integer, languages text[], interests text[], preferred_age_min integer, preferred_age_max integer, last_active_at timestamp with time zone, blurhash text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_viewer_profile_id uuid;
  v_viewer_gender text;
  v_viewer_visibility text;
  v_viewer_completed boolean;
  v_viewer_approved_at timestamptz;
  v_viewer_photo_count integer;
  v_viewer_location geography;
  v_viewer_country text;
  v_viewer_city_id public.profiles.city_id%TYPE;
  v_viewer_region_id integer;
  v_viewer_city_ids integer[];
  v_filter_city_ids integer[];
  v_gender_pref text := nullif(lower(trim(p_filters->>'gender_pref')), '');
  v_location_scope text := nullif(lower(trim(p_filters->>'location_scope')), '');
  v_max_distance_km integer;
  v_country_codes text[] := ARRAY[]::text[];
  v_diaspora_countries text[] := ARRAY[]::text[];
  v_mode text := coalesce(p_filters->>'browse_mode','all');
  v_page_size integer := least(greatest(coalesce(p_page_size, 20), 1), 20);
BEGIN
  IF auth.role() <> 'service_role' AND auth.uid() IS DISTINCT FROM p_viewer_id THEN
    RAISE EXCEPTION 'Discovery can only be requested for the signed-in user.';
  END IF;

  PERFORM private.assert_discovery_filter_entitlement(
    p_viewer_id,
    coalesce(p_filters, '{}'::jsonb)
  );

  SELECT
    p.id,
    p.gender::text,
    p.visibility,
    p.onboarding_completed,
    p.approved_at,
    p.location,
    upper(p.country_code::text),
    p.city_id,
    c.region_id,
    (
      SELECT count(*)::integer
      FROM public.photos ph
      WHERE ph.profile_id = p.id
        AND ph.admin_approved = true
        AND ph.nsfw_cleared = true
        AND ph.status = 'active'
        AND ph.order_index = 0
    )
  INTO
    v_viewer_profile_id,
    v_viewer_gender,
    v_viewer_visibility,
    v_viewer_completed,
    v_viewer_approved_at,
    v_viewer_location,
    v_viewer_country,
    v_viewer_city_id,
    v_viewer_region_id,
    v_viewer_photo_count
  FROM public.profiles p
  LEFT JOIN public.cities c ON c.id = p.city_id
  WHERE p.user_id = p_viewer_id;

  v_viewer_city_ids := private.matching_city_ids(v_viewer_city_id);
  IF nullif(trim(p_filters->>'city_id'), '') IS NOT NULL THEN
    -- The existing entitlement preflight also validates the city ID.
    v_filter_city_ids := private.matching_city_ids((p_filters->>'city_id')::integer);
  END IF;
  IF v_viewer_profile_id IS NULL THEN
    RETURN;
  END IF;

  IF v_viewer_visibility IS DISTINCT FROM 'visible'
      OR coalesce(v_viewer_completed, false) IS DISTINCT FROM true
      OR v_viewer_approved_at IS NULL
      OR coalesce(v_viewer_photo_count, 0) <= 0 THEN
    RETURN;
  END IF;

  -- Accept old clients while making the new location_scope contract canonical.
  IF coalesce((p_filters->>'diaspora_mode')::boolean, false) THEN
    v_location_scope := 'diaspora';
  ELSIF v_location_scope IS NULL THEN
    v_location_scope := CASE
      WHEN coalesce((p_filters->>'same_city')::boolean, false)
        THEN 'same_city'
      WHEN coalesce((p_filters->>'same_region')::boolean, false)
        THEN 'same_region'
      WHEN coalesce((p_filters->>'same_country')::boolean, false)
        THEN 'same_country'
      WHEN p_filters ? 'max_distance_km'
        THEN 'radius'
      WHEN p_filters ? 'country_codes'
        THEN 'countries'
      ELSE 'global'
    END;
  END IF;

  IF v_location_scope = 'same_state' THEN
    v_location_scope := 'same_region';
  ELSIF v_location_scope = 'anywhere' THEN
    v_location_scope := 'global';
  END IF;

  IF v_location_scope NOT IN (
    'global', 'same_city', 'same_region', 'same_country',
    'radius', 'countries', 'diaspora'
  ) THEN
    RAISE EXCEPTION 'invalid_location_scope' USING ERRCODE = '22023';
  END IF;

  IF p_filters ? 'country_codes' THEN
    IF jsonb_typeof(p_filters->'country_codes') <> 'array' THEN
      RAISE EXCEPTION 'country_codes_must_be_an_array' USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_filters->'country_codes') > 20 THEN
      RAISE EXCEPTION 'too_many_country_codes' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (
      SELECT 1
      FROM jsonb_array_elements_text(p_filters->'country_codes') item(value)
      WHERE upper(trim(item.value)) !~ '^[A-Z]{2}$'
    ) THEN
      RAISE EXCEPTION 'invalid_country_code' USING ERRCODE = '22023';
    END IF;
    SELECT coalesce(array_agg(code ORDER BY code), ARRAY[]::text[])
    INTO v_country_codes
    FROM (
      SELECT DISTINCT upper(trim(item.value)) AS code
      FROM jsonb_array_elements_text(p_filters->'country_codes') item(value)
    ) normalized;
  END IF;

  IF p_filters ? 'diaspora_countries' THEN
    IF jsonb_typeof(p_filters->'diaspora_countries') <> 'array' THEN
      RAISE EXCEPTION 'diaspora_countries_must_be_an_array'
        USING ERRCODE = '22023';
    END IF;
    IF jsonb_array_length(p_filters->'diaspora_countries') > 20 THEN
      RAISE EXCEPTION 'too_many_diaspora_countries' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (
      SELECT 1
      FROM jsonb_array_elements_text(p_filters->'diaspora_countries') item(value)
      WHERE upper(trim(item.value)) !~ '^[A-Z]{2}$'
    ) THEN
      RAISE EXCEPTION 'invalid_diaspora_country_code' USING ERRCODE = '22023';
    END IF;
    SELECT coalesce(array_agg(code ORDER BY code), ARRAY[]::text[])
    INTO v_diaspora_countries
    FROM (
      SELECT DISTINCT upper(trim(item.value)) AS code
      FROM jsonb_array_elements_text(p_filters->'diaspora_countries') item(value)
    ) normalized;
  END IF;

  IF cardinality(v_country_codes) > 0 AND EXISTS (
    SELECT 1
    FROM unnest(v_country_codes) requested(code)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE upper(c.iso_code::text) = requested.code
    )
  ) THEN
    RAISE EXCEPTION 'unknown_country_code' USING ERRCODE = '22023';
  END IF;

  IF cardinality(v_diaspora_countries) = 0
      AND v_location_scope = 'diaspora' THEN
    SELECT coalesce(
      array_agg(DISTINCT upper(code)) FILTER (WHERE code IS NOT NULL),
      ARRAY[]::text[]
    )
    INTO v_diaspora_countries
    FROM public.profile_preferences pp,
      unnest(coalesce(pp.preferred_countries, ARRAY[]::text[])) code
    WHERE pp.profile_id = v_viewer_profile_id;
  END IF;

  IF cardinality(v_diaspora_countries) > 0 AND EXISTS (
    SELECT 1
    FROM unnest(v_diaspora_countries) requested(code)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE upper(c.iso_code::text) = requested.code
    )
  ) THEN
    RAISE EXCEPTION 'unknown_diaspora_country_code' USING ERRCODE = '22023';
  END IF;

  IF v_location_scope = 'countries' AND cardinality(v_country_codes) = 0 THEN
    RAISE EXCEPTION 'country_selection_required' USING ERRCODE = '22023';
  END IF;

  IF v_location_scope = 'radius' THEN
    v_max_distance_km := (p_filters->>'max_distance_km')::integer;
    IF v_max_distance_km IS NULL
        OR v_max_distance_km < 1
        OR v_max_distance_km > 20000 THEN
      RAISE EXCEPTION 'invalid_distance_radius' USING ERRCODE = '22023';
    END IF;
    -- Below 10 km a moving origin turns the filter into a location probe.
    v_max_distance_km := greatest(v_max_distance_km, 10);
  END IF;

  

  IF v_mode NOT IN ('all','fresh','revisit','passed') THEN RAISE EXCEPTION 'invalid_browse_mode'; END IF;
  IF auth.uid()=p_viewer_id AND auth.role()='authenticated' THEN
    PERFORM private.enforce_member_feature_rate_limit('discovery_page',p_viewer_id,120,60);
  END IF;
  RETURN QUERY
  WITH eligible AS MATERIALIZED (
    SELECT
      progress.seen_at AS prior_seen_at,
      dp.profile_id,
      dp.user_id,
      dp.gender::text AS gender,
      dp.first_name::text AS first_name,
      dp.last_name_initial::text AS last_name_initial,
      dp.age,
      dp.city_name::text AS city_name,
      upper(dp.country_code::text) AS country_code,
      dp.city_id,
      candidate_city.region_id,
      dp.sect::text AS sect,
      dp.deen_level::text AS deen_level,
      dp.profession::text AS profession,
      dp.bio::text AS bio,
      dp.photo_url::text AS photo_url,
      dp.photo_count,
      dp.photo_privacy::text AS photo_privacy,
      dp.is_verified,
      CASE
        WHEN v_viewer_location IS NOT NULL AND dp.location IS NOT NULL
          THEN ST_Distance(dp.location, v_viewer_location) / 1000.0
        ELSE NULL
      END AS distance_km,
      least(100.0, greatest(0.0, coalesce(dp.rank_score, 0.0)))
        ::double precision AS quality_score,
      dp.marriage_timeline::text AS marriage_timeline,
      dp.height_cm,
      dp.complexion::text AS complexion,
      dp.mother_tongue::text AS mother_tongue,
      dp.smoking_habit::text AS smoking_habit,
      dp.community::text AS community,
      dp.diet_type::text AS diet_type,
      dp.living_expectation::text AS living_expectation,
      dp.quran_memorization::text AS quran_memorization,
      dp.religious_education::text AS religious_education,
      dp.willing_to_relocate::text AS willing_to_relocate,
      dp.previously_married::text AS previously_married,
      dp.family_type::text AS family_type,
      dp.children_count,
      coalesce(candidate_profile.languages, ARRAY[]::text[]) AS languages,
      coalesce(candidate_profile.interests, ARRAY[]::text[]) AS interests,
      dp.preferred_age_min,
      dp.preferred_age_max,
      dp.last_active_at,
      candidate_profile.last_active_at AS activity_at,
      dp.blurhash::text AS blurhash,
      coalesce(candidate_prefs.open_to_diaspora, false) AS open_to_diaspora
    FROM public.live_discovery_pool dp
    JOIN public.profiles candidate_profile
      ON candidate_profile.id = dp.profile_id
    LEFT JOIN public.cities candidate_city
      ON candidate_city.id = dp.city_id
    LEFT JOIN public.profile_preferences candidate_prefs
      ON candidate_prefs.profile_id = dp.profile_id
    LEFT JOIN private.discovery_progress progress
      ON progress.viewer=p_viewer_id AND progress.profile=dp.profile_id
    LEFT JOIN private.discovery_changes changes ON changes.profile=dp.profile_id
    WHERE dp.user_id <> p_viewer_id
      AND coalesce(progress.dismissed,false)=(v_mode='passed')
      AND (v_mode IN ('all','passed') OR
        (v_mode='fresh') = (
          (progress.seen_at IS NULL OR (changes.changed_at>progress.seen_at AND
            (progress.last_resurfaced_at IS NULL OR progress.last_resurfaced_at < now()-interval '24 hours')) IS TRUE)
          AND NOT EXISTS (SELECT FROM public.matches link
           WHERE (link.user_a,link.user_b) IN ((p_viewer_id,dp.user_id),(dp.user_id,p_viewer_id))
           AND link.status='active')
          AND NOT EXISTS (SELECT FROM public.interests link
           WHERE (link.sender_id,link.receiver_id) IN ((p_viewer_id,dp.user_id),(dp.user_id,p_viewer_id))
           AND link.status='pending')
          AND NOT EXISTS (SELECT FROM public.profile_bookmarks b
           WHERE b.user_id=p_viewer_id AND b.saved_user_id=dp.user_id)
        ))
      AND private.can_access_incognito_profile(p_viewer_id, dp.user_id)
      AND candidate_profile.visibility = 'visible'
      AND coalesce(candidate_profile.onboarding_completed, false) = true
      AND dp.photo_count > 0
      AND (
        lower(dp.gender::text) <> lower(v_viewer_gender)
        AND (v_gender_pref IS NULL OR lower(dp.gender::text) = v_gender_pref)
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.blocks b
        WHERE (b.blocker_id = p_viewer_id AND b.blocked_id = dp.user_id)
           OR (b.blocker_id = dp.user_id AND b.blocked_id = p_viewer_id)
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.reports hidden_report
        WHERE hidden_report.reporter_id = p_viewer_id
          AND hidden_report.reported_user_id = dp.user_id
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.matches rematch_guard
        WHERE (
          (rematch_guard.user_a = p_viewer_id AND rematch_guard.user_b = dp.user_id)
          OR (rematch_guard.user_b = p_viewer_id AND rematch_guard.user_a = dp.user_id)
        )
          AND rematch_guard.status IN ('blocked','reported')
      )

      AND ((p_filters ? 'age_min') IS FALSE
        OR dp.age >= (p_filters->>'age_min')::integer)
      AND ((p_filters ? 'age_max') IS FALSE
        OR dp.age <= (p_filters->>'age_max')::integer)
      AND (
        CASE WHEN p_filters->>'active_days' IS NOT NULL THEN
          candidate_profile.last_active_at BETWEEN now() - (p_filters->>'active_days')::integer * interval '24 hours' AND now()
        WHEN coalesce((p_filters->>'active_recently')::boolean, false) THEN
          candidate_profile.last_active_at BETWEEN now() - interval '336 hours' AND now()
        ELSE true END)
      AND (p_filters->>'joined_days' IS NULL OR
        candidate_profile.created_at BETWEEN now() - (p_filters->>'joined_days')::integer * interval '24 hours' AND now())
      AND (
        (coalesce((p_filters->>'verified_only')::boolean, false) IS FALSE
          OR dp.is_verified = true)
        AND (
          nullif(lower(trim(p_filters->>'trust_filter')), '') IS NULL
          OR (lower(trim(p_filters->>'trust_filter')) = 'photo'
              AND candidate_profile.photo_verified_at IS NOT NULL
              AND candidate_profile.photo_verification_paused_at IS NULL)
          OR (lower(trim(p_filters->>'trust_filter')) = 'guardian'
              AND candidate_profile.guardian_user_id IS NOT NULL)
        )
      )
      AND (nullif(p_filters->>'sect', '') IS NULL
        OR lower(coalesce(dp.sect::text, '')) = lower(p_filters->>'sect'))
      AND (nullif(p_filters->>'deen_level', '') IS NULL
        OR lower(coalesce(dp.deen_level::text, '')) = lower(p_filters->>'deen_level'))
      AND (nullif(p_filters->>'family_type', '') IS NULL
        OR lower(coalesce(dp.family_type::text, '')) = lower(p_filters->>'family_type'))
      AND (nullif(p_filters->>'marital_status', '') IS NULL
        OR lower(coalesce(dp.previously_married::text, '')) = lower(p_filters->>'marital_status'))
      AND (
        coalesce((p_filters->>'open_to_divorced')::boolean, true) = true
        OR coalesce(dp.previously_married::text, 'no') = 'no'
      )
      AND ((p_filters ? 'education_min') IS FALSE
        OR coalesce(dp.education_rank, 0) >= (p_filters->>'education_min')::integer)
      AND (nullif(p_filters->>'mother_tongue', '') IS NULL
        OR lower(coalesce(dp.mother_tongue::text, '')) = lower(p_filters->>'mother_tongue'))
      AND (nullif(p_filters->>'community', '') IS NULL
        OR lower(coalesce(dp.community::text, '')) = lower(p_filters->>'community'))
      AND (nullif(trim(p_filters->>'state_name'), '') IS NULL
        OR EXISTS (
          SELECT 1 FROM public.regions selected_region
          WHERE selected_region.id = candidate_city.region_id
            AND selected_region.country_code = 'IN'
            AND lower(selected_region.name) = lower(trim(p_filters->>'state_name'))
        ))
      AND (v_filter_city_ids IS NULL OR candidate_profile.city_id = ANY(v_filter_city_ids))
      AND (nullif(p_filters->>'living_expectation', '') IS NULL
        OR lower(coalesce(dp.living_expectation::text, '')) = lower(p_filters->>'living_expectation'))
      AND (nullif(p_filters->>'quran_memorization', '') IS NULL
        OR lower(coalesce(dp.quran_memorization::text, '')) = lower(p_filters->>'quran_memorization'))
      AND (nullif(p_filters->>'marriage_timeline', '') IS NULL
        OR lower(coalesce(dp.marriage_timeline::text, '')) = lower(p_filters->>'marriage_timeline'))
      AND (nullif(p_filters->>'willing_to_relocate', '') IS NULL
        OR lower(coalesce(dp.willing_to_relocate::text, '')) = lower(p_filters->>'willing_to_relocate'))
      AND (
        nullif(p_filters->>'has_children', '') IS NULL
        OR (p_filters->>'has_children' = 'yes' AND coalesce(dp.children_count, 0) > 0)
        OR (p_filters->>'has_children' = 'no' AND coalesce(dp.children_count, 0) = 0)
      )
      AND CASE v_location_scope
        WHEN 'same_city' THEN
          v_viewer_city_id IS NOT NULL AND dp.city_id = ANY(v_viewer_city_ids)
        WHEN 'same_region' THEN
          v_viewer_region_id IS NOT NULL
          AND candidate_city.region_id = v_viewer_region_id
        WHEN 'same_country' THEN
          v_viewer_country IS NOT NULL
          AND upper(dp.country_code::text) = v_viewer_country
        WHEN 'radius' THEN
          v_viewer_location IS NOT NULL
          AND dp.location IS NOT NULL
          AND ST_DWithin(
            dp.location,
            v_viewer_location,
            v_max_distance_km::double precision * 1000.0
          )
        WHEN 'countries' THEN
          upper(dp.country_code::text) = ANY(v_country_codes)
        WHEN 'diaspora' THEN
          coalesce(candidate_prefs.open_to_diaspora, false) = true
          AND (
            cardinality(v_diaspora_countries) = 0
            OR upper(dp.country_code::text) = ANY(v_diaspora_countries)
          )
        ELSE true
      END
  ), scored AS (
    SELECT
      e.*,
      (
        public.directional_preference_score(v_viewer_profile_id, e.profile_id)
        + public.directional_preference_score(e.profile_id, v_viewer_profile_id)
      ) / 2.0 AS mutual_preference_score,
      CASE
        WHEN v_viewer_city_id IS NOT NULL AND e.city_id = ANY(v_viewer_city_ids)
          THEN 100.0
        WHEN v_viewer_region_id IS NOT NULL AND e.region_id = v_viewer_region_id
          THEN 75.0
        WHEN v_viewer_country IS NOT NULL AND e.country_code = v_viewer_country
          THEN 55.0
        WHEN e.distance_km IS NOT NULL AND e.distance_km <= 250.0
          THEN greatest(20.0, 50.0 - (e.distance_km / 10.0))
        ELSE 10.0
      END AS location_score
    FROM eligible e
  ), ranked AS (
    SELECT
      s.*,
      (
        -- Base + boost is 0..115. Reserve a separate cursor band for updates.
        CASE WHEN v_mode='fresh' AND s.prior_seen_at IS NOT NULL THEN -128.0 ELSE 0.0 END
        + s.mutual_preference_score * 0.72
        + s.quality_score * 0.10
        + CASE
            WHEN s.activity_at >= now() - interval '1 day'   THEN 8.0
            WHEN s.activity_at >= now() - interval '7 days'  THEN 6.0
            WHEN s.activity_at >= now() - interval '30 days' THEN 4.0
            WHEN s.activity_at >= now() - interval '90 days' THEN 2.0
            ELSE 0.0
          END
        + s.location_score * 0.10
        + CASE WHEN EXISTS (
            SELECT 1 FROM public.profiles boosted
            WHERE boosted.id = s.profile_id
              AND boosted.is_boosted IS TRUE
              AND boosted.boost_expires_at > now()
          ) THEN 15.0 ELSE 0.0 END
      )::double precision AS recommendation_score
    FROM scored s
  )
  SELECT
    r.profile_id, r.user_id, r.gender, r.first_name, r.last_name_initial,
    r.age, r.city_name, r.country_code, r.sect, r.deen_level,
    r.profession, r.bio, r.photo_url, r.photo_count, r.photo_privacy,
    r.is_verified, NULL::double precision, r.recommendation_score,
    r.marriage_timeline, r.height_cm, r.complexion, r.mother_tongue,
    r.smoking_habit, r.community, r.diet_type, r.living_expectation,
    r.quran_memorization, r.religious_education, r.willing_to_relocate,
    r.previously_married, r.family_type, r.children_count, r.languages,
    r.interests, NULL::integer, NULL::integer,
    r.last_active_at, r.blurhash
  FROM ranked r
  WHERE p_cursor_score IS NULL OR r.recommendation_score < p_cursor_score
    OR (r.recommendation_score = p_cursor_score AND r.profile_id < p_cursor_id)
  ORDER BY r.recommendation_score DESC, r.profile_id DESC
  LIMIT v_page_size;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_discovery_feed_page(p_viewer_id uuid, p_cursor_score double precision DEFAULT NULL::double precision, p_cursor_id uuid DEFAULT NULL::uuid, p_page_size integer DEFAULT 20, p_filters jsonb DEFAULT '{}'::jsonb, p_include_revision boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  v_token text;
  v_rows jsonb;
  v_has_history boolean := false;
BEGIN
  IF p_include_revision THEN
    SELECT revision.revision_token
    INTO v_token
    FROM public.get_my_discovery_revision(coalesce(p_filters, '{}'::jsonb))
      revision
    LIMIT 1;
  END IF;

  SELECT coalesce(jsonb_agg((to_jsonb(feed) - 'ordinality') ||
    CASE WHEN p_filters->>'browse_mode'='fresh' AND feed.rank_score<0
         THEN '{"discovery_updated":true}'::jsonb ELSE '{}'::jsonb END ORDER BY feed.ordinality), '[]'::jsonb)
  INTO v_rows
  FROM public.get_discovery_feed(
    p_viewer_id,
    p_cursor_score,
    p_cursor_id,
    p_page_size,
    coalesce(p_filters, '{}'::jsonb)
  ) WITH ORDINALITY AS feed;



  IF p_filters->>'browse_mode'='fresh' AND p_cursor_score IS NULL AND v_rows='[]'::jsonb THEN
    SELECT EXISTS(SELECT FROM public.get_discovery_feed(p_viewer_id,NULL,NULL,1,
      p_filters || '{"browse_mode":"revisit"}'::jsonb)) INTO v_has_history;
  END IF;
  RETURN jsonb_build_object('revision_token',v_token,'rows',v_rows,'caught_up',v_has_history);
END;
$function$
;

CREATE OR REPLACE FUNCTION private.cleanup_operational_history()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_cron bigint := 0;
  v_jobs bigint := 0;
  v_signup bigint := 0;
  v_rank bigint := 0;
  v_admin_alerts bigint := 0;
  v_admin_logins bigint := 0;
  v_view_seen bigint := 0;
  v_send_receipts bigint := 0;
  v_deliveries bigint := 0;
  v_dead_pushes bigint := 0;
BEGIN
  DELETE FROM cron.job_run_details
  WHERE end_time IS NOT NULL
    AND end_time < now() - interval '14 days';
  GET DIAGNOSTICS v_cron = ROW_COUNT;
  v_cron := v_cron + private.prune_cron_successes();

  DELETE FROM private.job_runs
  WHERE finished_at IS NOT NULL
    AND finished_at < now() - interval '30 days';
  GET DIAGNOSTICS v_jobs = ROW_COUNT;

  DELETE FROM private.signup_consent_transactions
  WHERE (
      consumed_at IS NULL
      AND expires_at < now() - interval '1 day'
    ) OR (
      consumed_at IS NOT NULL
      AND consumed_at < now() - interval '30 days'
    );
  GET DIAGNOSTICS v_signup = ROW_COUNT;

  DELETE FROM public.glicko_interactions
  WHERE processed = true
    AND created_at < now() - interval '90 days';
  GET DIAGNOSTICS v_rank = ROW_COUNT;

  DELETE FROM public.admin_notifications
  WHERE is_read = true
    AND created_at < now() - interval '180 days';
  GET DIAGNOSTICS v_admin_alerts = ROW_COUNT;

  DELETE FROM public.admin_login_attempts
  WHERE created_at < now() - interval '90 days';
  GET DIAGNOSTICS v_admin_logins = ROW_COUNT;

  DELETE FROM private.discovery_progress WHERE NOT dismissed AND seen_at<now()-interval '60 days';
  DELETE FROM private.discovery_changes WHERE changed_at<now()-interval '60 days';

  DELETE FROM public.profile_view_daily_seen
  WHERE first_viewed_at < now() - interval '60 days';
  GET DIAGNOSTICS v_view_seen = ROW_COUNT;

  -- Receipts have no timestamp of their own; the message carries it.
  DELETE FROM private.chat_send_receipts r
  WHERE NOT EXISTS (
    SELECT 1 FROM public.messages m
    WHERE m.id = r.message_id
      AND m.created_at >= now() - interval '30 days'
  );
  GET DIAGNOSTICS v_send_receipts = ROW_COUNT;

  DELETE FROM private.notification_deliveries
  WHERE updated_at < now() - interval '90 days';
  GET DIAGNOSTICS v_deliveries = ROW_COUNT;

  DELETE FROM public.notifications
  WHERE sent_at IS NULL
    AND attempt_count >= 8
    AND created_at < now() - interval '7 days';
  GET DIAGNOSTICS v_dead_pushes = ROW_COUNT;

  RETURN jsonb_build_object(
    'cron_history_deleted', v_cron,
    'worker_history_deleted', v_jobs,
    'temporary_signup_transactions_deleted', v_signup,
    'processed_ranking_events_deleted', v_rank,
    'read_admin_notifications_deleted', v_admin_alerts,
    'admin_login_attempts_deleted', v_admin_logins,
    'profile_view_daily_seen_deleted', v_view_seen,
    'chat_send_receipts_deleted', v_send_receipts,
    'notification_deliveries_deleted', v_deliveries,
    'undeliverable_notifications_deleted', v_dead_pushes
  );
END;
$function$
;
