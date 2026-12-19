-- Staging only. Kept separate from production migrations.
DO $guard$ BEGIN
  IF NOT EXISTS(SELECT FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
    AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'Requires staging'; END IF;
END $guard$;


-- Staging member pilot. A continuous page is ordered by three disjoint
-- score ranges, with the same cursor and eligibility rules in every range.
-- Existing fresh, revisit, passed and legacy queries retain their semantics.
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

  IF v_mode NOT IN ('all','fresh','revisit','passed','initial','continuous') THEN RAISE EXCEPTION 'invalid_browse_mode'; END IF;
  IF auth.uid()=p_viewer_id AND auth.role()='authenticated' THEN
    PERFORM private.enforce_member_feature_rate_limit('discovery_page',p_viewer_id,120,60);
  END IF;
  RETURN QUERY
  WITH candidates AS MATERIALIZED (
    SELECT
      CASE WHEN v_mode IN ('all','passed') THEN true ELSE (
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
        ) END AS fresh_candidate,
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
  ), eligible AS (
    SELECT * FROM candidates c WHERE v_mode='continuous' OR c.fresh_candidate=(v_mode<>'revisit')
    UNION ALL
    (SELECT * FROM candidates c WHERE v_mode='initial' AND NOT c.fresh_candidate
       AND NOT EXISTS (SELECT FROM candidates x WHERE x.fresh_candidate) LIMIT 1)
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
        CASE WHEN v_mode='initial' AND NOT s.fresh_candidate THEN -512.0
             WHEN v_mode='continuous' AND NOT s.fresh_candidate THEN -256.0
             WHEN v_mode IN ('fresh','initial','continuous') AND s.prior_seen_at IS NOT NULL THEN -128.0
             ELSE 0.0 END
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
    CASE WHEN p_filters->>'browse_mode'='continuous' AND feed.rank_score < -128
         THEN '{"discovery_earlier":true}'::jsonb
         WHEN p_filters->>'browse_mode' IN ('fresh','continuous') AND feed.rank_score<0
         THEN '{"discovery_updated":true}'::jsonb ELSE '{}'::jsonb END ORDER BY feed.ordinality), '[]'::jsonb)
  INTO v_rows
  FROM public.get_discovery_feed(
    p_viewer_id,
    p_cursor_score,
    p_cursor_id,
    p_page_size,
    CASE WHEN p_filters->>'browse_mode'='fresh' AND p_cursor_score IS NULL
      THEN p_filters || '{"browse_mode":"initial"}'::jsonb
      ELSE coalesce(p_filters, '{}'::jsonb) END
  ) WITH ORDINALITY AS feed;

  IF p_filters->>'browse_mode' IN ('initial','fresh') AND (v_rows->0->>'rank_score')::double precision < -256.0 THEN
    v_rows := '[]'::jsonb;
    v_has_history := true;
  END IF;
  RETURN jsonb_build_object('revision_token',v_token,'rows',v_rows,'caught_up',v_has_history);
END;
$function$
;

CREATE INDEX notifications_pilot_reply ON public.notifications (deep_link,user_id)
  WHERE type='pilot_reply' AND read_at IS NULL;
CREATE FUNCTION private.pilot_reply_copy(lang text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 SELECT CASE split_part(replace(lower(lang),'_','-'),'-',1)
  WHEN 'hi' THEN 'आपके लिए एक नया संदेश है।'
  WHEN 'ur' THEN 'آپ کے لیے ایک نیا پیغام ہے۔'
  WHEN 'bn' THEN 'আপনার জন্য একটি নতুন বার্তা এসেছে।'
  WHEN 'ar' THEN 'لديك رسالة جديدة.'
  WHEN 'de' THEN 'Du hast eine neue Nachricht.'
  WHEN 'fr' THEN 'Vous avez un nouveau message.'
  WHEN 'tr' THEN 'Yeni bir mesajınız var.'
  WHEN 'ms' THEN 'Anda mempunyai mesej baharu.'
  WHEN 'id' THEN 'Anda punya pesan baru.'
  ELSE 'You have a new message.' END;
$$;
REVOKE ALL ON FUNCTION private.pilot_reply_copy(text) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION private.pilot_reply_current(recipient uuid,link text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
  SELECT EXISTS (
    SELECT FROM private.pilot_intros t JOIN public.matches m ON m.id=t.pair
    WHERE link='silarah://before-nikah/'||t.pair AND t.until_at>now()
      AND m.status='active' AND m.hidden_by_a_at IS NULL AND m.hidden_by_b_at IS NULL
      AND recipient IN (m.user_a,m.user_b) AND cardinality(t.lines)>0
      AND (recipient=t.member)=(cardinality(t.lines)%2=0)
      AND NOT public.has_active_premium(t.member)
      AND private.guardian_approvals_complete(t.pair)
      AND NOT EXISTS (SELECT FROM public.guardian_chat_mirrors WHERE match_id=t.pair)
      AND NOT EXISTS (SELECT FROM public.blocks WHERE (blocker_id,blocked_id)
                      IN ((m.user_a,m.user_b),(m.user_b,m.user_a)))
      AND NOT EXISTS (SELECT FROM public.reports WHERE (reporter_id,reported_user_id)
                      IN ((m.user_a,m.user_b),(m.user_b,m.user_a)))
      AND (SELECT count(*) FROM public.users u JOIN public.profiles p ON p.user_id=u.id
        WHERE u.id IN (m.user_a,m.user_b) AND NOT coalesce(u.is_banned,false)
          AND NOT coalesce(u.is_shadowbanned,false) AND u.deleted_at IS NULL
          AND u.profile_owner_type::text IS DISTINCT FROM 'guardian'
          AND coalesce(u.messaging_suspended_until,now())<=now()
          AND p.visibility='visible' AND p.onboarding_completed)=2
  );
$$;
REVOKE ALL ON FUNCTION private.pilot_reply_current(uuid,text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.pilot_match(p_pair uuid, p_action text DEFAULT 'read'::text, p_topic integer DEFAULT NULL::integer, p_choice integer DEFAULT NULL::integer, p_shared boolean DEFAULT false, p_turn integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE me uuid:=private.assert_authenticated(); peer uuid:=private.pilot_pair(p_pair);
  man uuid; trial private.pilot_intros; eligible boolean; answers jsonb; next_turn int;
BEGIN
  IF p_action<>'read' THEN PERFORM private.enforce_member_feature_rate_limit('chat_send',me,60,60); END IF;
  -- Questions are available to both participants. Only mutual opt-in reveals an answer.
  -- Topic 7 is a separate, explicitly shared readiness signal for this match.
  IF p_action IN ('save','erase') THEN
    IF p_topic IS NULL OR p_topic NOT BETWEEN 0 AND 7 THEN RAISE EXCEPTION 'invalid_topic'; END IF;
    IF p_action='erase' THEN
      DELETE FROM private.pilot_answers WHERE pair=p_pair AND member=me AND topic=p_topic;
    ELSE
      IF p_shared IS NULL OR p_choice IS NULL OR p_choice NOT BETWEEN 0 AND 2 THEN
        RAISE EXCEPTION 'invalid_choice'; END IF;
      IF EXISTS(SELECT FROM private.pilot_answers a JOIN private.pilot_answers b
          ON b.pair=a.pair AND a.topic=b.topic AND b.member=peer AND b.shared
          WHERE a.pair=p_pair AND a.member=me AND a.topic=p_topic AND a.shared
          AND a.choice<>p_choice AND a.topic<>7)
        THEN RAISE EXCEPTION 'withdraw_first'; END IF;
      INSERT INTO private.pilot_answers(pair,member,topic,choice,shared)
        VALUES(p_pair,me,p_topic,p_choice,p_shared)
        ON CONFLICT(pair,member,topic) DO UPDATE SET choice=excluded.choice,shared=excluded.shared;
    END IF;
  END IF;
  SELECT jsonb_agg(jsonb_build_object('mine',a.choice,'shared',coalesce(a.shared,false),
    'other',CASE WHEN b.shared AND (a.shared OR t=7) THEN b.choice END) ORDER BY t)
    INTO answers FROM generate_series(0,7) t
    LEFT JOIN private.pilot_answers a ON a.pair=p_pair AND a.member=me AND a.topic=t
    LEFT JOIN private.pilot_answers b ON b.pair=p_pair AND b.member=peer AND b.topic=t;
  SELECT id INTO man FROM public.users WHERE id IN (me,peer) AND lower(gender::text)='male';
  eligible:=man IS NOT NULL AND EXISTS(SELECT FROM public.users WHERE id IN (me,peer)
      AND lower(gender::text)='female') AND NOT public.has_active_premium(man)
      AND NOT EXISTS(SELECT FROM public.guardian_chat_mirrors WHERE match_id=p_pair)
      AND NOT EXISTS(SELECT FROM public.users WHERE id IN (me,peer) AND profile_owner_type::text='guardian');
  SELECT * INTO trial FROM private.pilot_intros WHERE member=man;
  IF p_action='say' THEN
    IF NOT eligible OR p_choice IS NULL OR p_choice NOT BETWEEN 0 AND 7
       OR p_turn IS NULL OR p_turn NOT BETWEEN 0 AND 5 THEN RAISE EXCEPTION 'unavailable'; END IF;
    IF trial.member IS NULL AND me=man AND p_turn=0 THEN
      INSERT INTO private.pilot_intros(member,pair) VALUES(man,p_pair)
         ON CONFLICT DO NOTHING;
    END IF;
    SELECT * INTO trial FROM private.pilot_intros WHERE member=man FOR UPDATE;
    IF trial.pair IS DISTINCT FROM p_pair OR trial.until_at<=clock_timestamp()
        OR cardinality(trial.lines)<>p_turn OR (me=man)<>(p_turn%2=0)
        OR p_choice=ANY(trial.lines) THEN RAISE EXCEPTION 'unavailable'; END IF;
    UPDATE private.pilot_intros SET lines=array_append(lines,p_choice::smallint)
      WHERE member=man RETURNING * INTO trial;
    -- Only the committed, expected turn queues an alert. Answer drafts and
    -- shared questionnaire responses never enter a notification payload.
    UPDATE public.notifications SET read_at=now()
      WHERE type='pilot_reply' AND deep_link='silarah://before-nikah/'||p_pair
        AND read_at IS NULL AND user_id IN(me,peer);
    PERFORM public.queue_notification(peer,'pilot_reply','Silarah',
       private.pilot_reply_copy((SELECT preferred_language FROM public.users WHERE id=peer)),
       'silarah://before-nikah/'||p_pair);
  ELSIF p_action NOT IN ('read','save','erase') THEN RAISE EXCEPTION 'invalid_action';
  END IF;
  next_turn:=coalesce(cardinality(trial.lines),0);
  RETURN jsonb_build_object('reply_id',
    (SELECT id FROM public.notifications n WHERE n.type='pilot_reply'
      AND n.user_id=me AND n.deep_link='silarah://before-nikah/'||p_pair
      AND eligible AND trial.pair=p_pair AND trial.until_at>now()
      AND n.read_at IS NULL ORDER BY n.created_at DESC LIMIT 1),'answers',answers,'first',man=me,'intro',
    CASE WHEN eligible AND ((trial.member IS NULL AND me=man)
        OR (trial.pair=p_pair AND trial.until_at>clock_timestamp()))
      THEN jsonb_build_object('lines',coalesce(trial.lines,'{}'::smallint[]),
          'until',trial.until_at,'canSend',next_turn<6 AND ((me=man)=(next_turn%2=0))) END);
END $function$;
CREATE OR REPLACE FUNCTION private.pilot_close()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  DELETE FROM private.pilot_answers WHERE pair=NEW.id;
  UPDATE private.pilot_intros SET lines='{}',until_at=now() WHERE pair=NEW.id;
  DELETE FROM public.notifications WHERE type='pilot_reply'
    AND deep_link='silarah://before-nikah/'||NEW.id;
  RETURN NEW;
END $function$;
CREATE OR REPLACE FUNCTION public.notification_push_enabled(p_user_id uuid, p_type text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN p_type IN ('pilot_reply', 'new_message', 'guardian_message_mirror', 'guardian_sent_message') THEN coalesce(np.new_message, true)
    WHEN p_type IN ('interest_received', 'new_interest', 'photo_access_request') THEN coalesce(np.new_interest, true)
    WHEN p_type IN ('interest_accepted', 'photo_access_granted', 'match', 'match_accepted') THEN coalesce(np.interest_accepted, true)
    WHEN p_type = 'profile_view' THEN coalesce(np.profile_view, true)
    WHEN p_type IN ('profile_returned_to_review', 'profile_live', 'photo_approved', 'photo_rejected') THEN coalesce(np.profile_live, true)
    WHEN p_type = 'interest_expiring' THEN coalesce(np.interest_expiring, true)
    WHEN p_type IN ('inactive_nudge', 'profile_nudge', 'signup_reminder', 'resume_invite') THEN coalesce(np.inactive_nudge, true)
    WHEN p_type IN ('boost_ready', 'boost_available') THEN coalesce(np.boost_available, true)
    WHEN p_type IN ('referral_reward', 'referral_completed') THEN true
    WHEN p_type = 'new_compatible_profiles' THEN coalesce(np.new_compatible_profiles, true)
    WHEN p_type = 'festival_greeting' THEN coalesce(np.festival_greetings, true)
    ELSE true
  END
  FROM (SELECT p_user_id AS user_id) target
  LEFT JOIN public.notification_prefs np ON np.user_id = target.user_id;
$function$;
CREATE OR REPLACE FUNCTION public.checkout_notifications(batch_size integer DEFAULT 100)
 RETURNS TABLE(id uuid, user_id uuid, type text, title text, body text, deep_link text, lease_token uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'service_role_required' USING ERRCODE = 'P0001';
  END IF;
  UPDATE public.notifications
  SET delivery_status = 'pending', processing_at = NULL, lease_token = NULL
  WHERE delivery_status = 'processing'
    AND processing_at < now() - interval '5 minutes'
    AND sent_at IS NULL;

  -- Recheck consent, safety and expiry when a quiet-hour delay or retry ends.
  DELETE FROM public.notifications n
  WHERE n.type='pilot_reply' AND n.delivery_status='pending' AND n.sent_at IS NULL
    AND (n.read_at IS NOT NULL OR NOT private.pilot_reply_current(n.user_id,n.deep_link));

  DELETE FROM public.notifications n
  WHERE n.sent_at IS NULL AND n.delivery_status = 'pending'
    AND (
      (n.type = 'inactive_nudge' AND NOT EXISTS (
        SELECT FROM private.inactivity_reminder_audience a
        WHERE a.user_id = n.user_id AND a.due_at <= n.created_at
      ))
      OR (n.type = 'profile_nudge' AND NOT EXISTS (
        SELECT FROM public.profiles p
        WHERE p.user_id = n.user_id AND p.visibility = 'visible'
          AND p.last_active_at > now() - interval '3 days'
      ))
    );

  -- Revalidate after quiet hours or an expired delivery lease. Changes
  -- to signup progress, visibility, activity or consent invalidate the push.
  DELETE FROM public.notifications n
  WHERE n.sent_at IS NULL AND n.delivery_status = 'pending'
    AND n.type IN ('signup_reminder', 'resume_invite')
    AND NOT EXISTS (
      SELECT FROM private.member_recovery_audience a
      JOIN private.member_recovery r ON r.user_id = a.user_id
      WHERE a.user_id = n.user_id AND a.kind = n.type
        AND r.queued_at = n.created_at AND r.queued_activity = a.activity_at
        AND r.queued_step IS NOT DISTINCT FROM a.step
        AND n.created_at > now() - interval '24 hours'
        AND ((a.kind = 'signup_reminder' AND r.signup_milestone = a.milestone)
             OR (a.kind = 'resume_invite' AND r.invited_at = n.created_at))
    );

  -- Rows queued before the account was deleted or banned are never pushed.
  UPDATE public.notifications n
  SET sent_at = now(),
      delivery_status = 'in_app_only',
      last_error_code = 'recipient_unavailable'
  FROM public.users u
  WHERE u.id = n.user_id
    AND n.sent_at IS NULL
    AND n.delivery_status = 'pending'
    AND (u.deleted_at IS NOT NULL OR coalesce(u.is_banned, false));

  UPDATE public.notifications n
  SET sent_at = now(), delivery_status = 'in_app_only'
  WHERE n.sent_at IS NULL
    AND n.scheduled_at <= now()
    AND NOT public.notification_push_enabled(n.user_id, n.type);

  RETURN QUERY
  UPDATE public.notifications n
  SET delivery_status = 'processing',
      processing_at = now(),
      lease_token = gen_random_uuid(),
      attempt_count = n.attempt_count + 1
  WHERE n.id IN (
    SELECT q.id
    FROM public.notifications q
    WHERE q.sent_at IS NULL
      AND q.scheduled_at <= now()
      AND q.next_attempt_at <= now()
      AND q.delivery_status = 'pending'
      AND q.attempt_count < 8
      AND public.notification_push_enabled(q.user_id, q.type)
      AND NOT EXISTS (
        SELECT 1 FROM public.users u
        WHERE u.id = q.user_id
          AND (u.deleted_at IS NOT NULL OR coalesce(u.is_banned, false))
      )
    ORDER BY q.scheduled_at, q.id
    LIMIT least(greatest(batch_size, 1), 100)
    FOR UPDATE SKIP LOCKED
  )
  RETURNING n.id, n.user_id, n.type, n.title, n.body, n.deep_link, n.lease_token;
END;
$function$;

-- Preserve exact local times, including a previously disabled equal-time window.
ALTER TABLE public.notification_prefs ADD COLUMN quiet_hours_enabled boolean NOT NULL DEFAULT true;
UPDATE public.notification_prefs SET quiet_hours_enabled=false
 WHERE quiet_start=quiet_end;
ALTER TABLE public.notifications ADD COLUMN deferred_by_quiet_hours boolean NOT NULL DEFAULT false;
CREATE OR REPLACE FUNCTION private.call_in_quiet_hours(p_user uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_tz text;
  v_start time;
  v_end time;
  v_local time;
BEGIN
  SELECT
    CASE WHEN EXISTS (SELECT 1 FROM private.timezone_names tz WHERE tz.name = u.timezone)
      THEN u.timezone ELSE 'UTC' END,
    CASE WHEN np.quiet_hours_enabled IS FALSE THEN coalesce(np.quiet_end,time '08:00')
         ELSE coalesce(np.quiet_start,time '23:00') END,
    coalesce(np.quiet_end, time '08:00')
  INTO v_tz, v_start, v_end
  FROM public.users u
  LEFT JOIN public.notification_prefs np ON np.user_id = u.id
  WHERE u.id = p_user;
  IF v_tz IS NULL THEN RETURN false; END IF;
  v_local := (now() AT TIME ZONE v_tz)::time;
  RETURN CASE
    WHEN v_start = v_end THEN false
    WHEN v_start < v_end THEN v_local >= v_start AND v_local < v_end
    ELSE v_local >= v_start OR v_local < v_end
  END;
END;
$function$;
CREATE OR REPLACE FUNCTION public.queue_notification(p_user_id uuid, p_type text, p_title text, p_body text, p_deep_link text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_tz text;
  v_start time;
  v_end time;
  v_local timestamp;
  v_local_time time;
  v_local_date date;
  v_deliver_local timestamp;
  v_deliver_at timestamptz;
  v_quiet boolean;
  v_deep_link text := nullif(pg_catalog.btrim(p_deep_link), '');
BEGIN
  IF v_deep_link IS NOT NULL AND v_deep_link NOT LIKE 'silarah://%' THEN
    v_deep_link := CASE
      WHEN v_deep_link = '/help-support' THEN 'silarah://help-support'
      WHEN v_deep_link = '/home?tab=0' THEN 'silarah://discover'
      WHEN v_deep_link = '/home?tab=1' THEN 'silarah://interests'
      WHEN v_deep_link = '/home?tab=2' THEN 'silarah://chat'
      WHEN v_deep_link = '/home?tab=3' THEN 'silarah://profile'
      WHEN v_deep_link = '/profile' THEN 'silarah://profile'
      WHEN v_deep_link = '/verify' THEN 'silarah://verify-identity'
      WHEN v_deep_link = '/badge-verification' THEN 'silarah://verify'
      WHEN v_deep_link = '/photo-requests' THEN 'silarah://photo-requests'
      WHEN v_deep_link = '/notifications' THEN 'silarah://notifications'
      WHEN v_deep_link = '/subscription' THEN 'silarah://subscription'
      WHEN v_deep_link = '/edit-profile' THEN 'silarah://complete-profile'
      WHEN v_deep_link = '/edit-profile?section=photos' THEN 'silarah://photos'
      WHEN v_deep_link ~ '^/chat/[A-Za-z0-9_-]+$'
        THEN 'silarah://chat/' || pg_catalog.substr(v_deep_link, 7)
      WHEN v_deep_link ~ '^/profile/[A-Za-z0-9_-]+$'
        THEN 'silarah://profile/' || pg_catalog.substr(v_deep_link, 10)
      ELSE NULL
    END;

    IF v_deep_link IS NULL THEN
      RAISE EXCEPTION 'Unsupported notification deep link'
        USING ERRCODE = '22023';
    END IF;
  END IF;

  -- Deleted and banned accounts receive nothing.
  IF EXISTS (
    SELECT 1 FROM public.users u
    WHERE u.id = p_user_id
      AND (u.deleted_at IS NOT NULL OR coalesce(u.is_banned, false))
  ) THEN
    RETURN;
  END IF;

  SELECT
    CASE WHEN EXISTS (
      SELECT 1
      FROM private.timezone_names
      WHERE name = u.timezone
    ) THEN u.timezone ELSE 'UTC' END,
    CASE WHEN np.quiet_hours_enabled IS FALSE THEN coalesce(np.quiet_end,time '08:00')
         ELSE coalesce(np.quiet_start,time '23:00') END,
    coalesce(np.quiet_end, time '08:00')
  INTO v_tz, v_start, v_end
  FROM public.users u
  LEFT JOIN public.notification_prefs np ON np.user_id = u.id
  WHERE u.id = p_user_id;

  IF v_tz IS NULL THEN
    v_tz := 'UTC';
  END IF;

  v_local := pg_catalog.now() AT TIME ZONE v_tz;
  v_local_time := v_local::time;
  v_local_date := v_local::date;
  v_quiet := CASE
    WHEN v_start = v_end THEN false
    WHEN v_start < v_end
      THEN v_local_time >= v_start AND v_local_time < v_end
    ELSE v_local_time >= v_start OR v_local_time < v_end
  END;

  IF NOT v_quiet THEN
    v_deliver_at := pg_catalog.now();
  ELSE
    v_deliver_local := CASE
      WHEN v_start < v_end THEN v_local_date + v_end
      WHEN v_local_time >= v_start THEN (v_local_date + 1) + v_end
      ELSE v_local_date + v_end
    END;
    v_deliver_at := v_deliver_local AT TIME ZONE v_tz;
  END IF;

  INSERT INTO public.notifications(
    user_id,
    type,
    title,
    body,
    deep_link,
    scheduled_at,
    next_attempt_at,
    deferred_by_quiet_hours
  )
  VALUES (
    p_user_id,
    p_type,
    pg_catalog.left(p_title, 160),
    pg_catalog.left(p_body, 1000),
    v_deep_link,
    v_deliver_at,
    v_deliver_at,
    v_quiet
  );
END;
$function$;

-- Release only unattempted delivery held by this quiet window. Do not move
-- scheduled campaigns, suppressions, leases or backoff retries forward.
CREATE FUNCTION private.pilot_quiet_disabled() RETURNS trigger
 LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  UPDATE public.notifications SET scheduled_at=now(),next_attempt_at=now(),deferred_by_quiet_hours=false
    WHERE user_id=NEW.user_id AND deferred_by_quiet_hours AND delivery_status='pending'
      AND read_at IS NULL AND scheduled_at>now() AND attempt_count=0 AND sent_at IS NULL
      AND next_attempt_at=scheduled_at;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.pilot_quiet_disabled() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER pilot_quiet_disabled AFTER UPDATE OF quiet_hours_enabled ON public.notification_prefs
 FOR EACH ROW WHEN (OLD.quiet_hours_enabled AND NOT NEW.quiet_hours_enabled)
 EXECUTE FUNCTION private.pilot_quiet_disabled();
