-- Staging or fresh local CI. Run with supabase db query --remote=ykmgkrveucslglxvcyss
--   --file supabase/tests/inactivity_discovery_test.sql --yes -o json
-- The last SELECT reports each rule. No member data leaves the transaction.
BEGIN;
SET LOCAL statement_timeout = '45s';
SET LOCAL lock_timeout = '5s';
SET LOCAL request.jwt.claims = '{"role":"service_role"}';

DO $guard$
DECLARE
  configured_url text := coalesce(nullif(rtrim(current_setting('app.supabase_url', true), '/'), ''),
    (SELECT rtrim(decrypted_secret, '/') FROM vault.decrypted_secrets
     WHERE name = 'silarah_supabase_url'));
BEGIN
  IF configured_url IS NOT NULL AND split_part(split_part(configured_url, '://', 2), '.', 1) <> 'ykmgkrveucslglxvcyss'
     AND configured_url !~ '^http://(127\.0\.0\.1|localhost|kong)(:|$)' THEN
    RAISE EXCEPTION 'Discovery fixtures require the staging project';
  END IF;
END $guard$;

CREATE TEMP TABLE t_results (
  n integer GENERATED ALWAYS AS IDENTITY, name text, ok boolean NOT NULL
) ON COMMIT DROP;
CREATE FUNCTION pg_temp.ok(rule text, passed boolean) RETURNS void LANGUAGE sql AS $$
  INSERT INTO t_results(name, ok) VALUES (rule, coalesce(passed, false));
$$;

-- Inspect the scheduler without ever running the old database-wide UPDATE.
SELECT pg_temp.ok('No active job pauses inactive members', NOT EXISTS (
  SELECT FROM cron.job WHERE active AND
    (jobname = 'hide_inactive_profiles_daily' OR command ILIKE '%hide_inactive_profiles%')
));

-- Use existing directory entries on staging and seed missing states in CI.
-- A unique sect filter isolates the feed even for free accounts. Give stale profiles the
-- larger UUIDs, so a descending UUID tie-break alone would put them first.
CREATE TEMP TABLE members ON COMMIT DROP AS
WITH run AS (
  SELECT gen_random_uuid()::text AS batch,
         coalesce((SELECT min(c.id) FROM public.cities c JOIN public.regions r ON r.id = c.region_id
           WHERE r.country_code = 'IN' AND r.name = 'Telangana'),
           public.get_or_create_city('QA Home','Telangana','India','IN',17.31,78.42)) AS home,
         coalesce((SELECT min(c.id) FROM public.cities c JOIN public.regions r ON r.id = c.region_id
           WHERE r.country_code = 'IN' AND r.name = 'Karnataka'),
           public.get_or_create_city('QA Away','Karnataka','India','IN',12.29,76.64)) AS away
), cases(n, label, days_away) AS (VALUES
  (1, 'viewer', 0), (2, 'recent_a', 3), (3, 'recent_b', 3),
  (4, 'day31', 31), (5, 'day91', 91), (6, 'private', 120),
  (7, 'day13', 13), (8, 'day15', 15), (9, 'unknown', NULL),
  (10, 'manual', 91), (11, 'no_photo', 0), (12, 'secondary_only', 0),
  (13, 'rejected', 0), (14, 'removing', 0), (15, 'same_gender', 0),
  (16, 'blocked', 0), (17, 'blocked_by', 0), (18, 'reported', 0),
  (19, 'suspended', 0), (20, 'deactivated', 0), (21, 'unfinished', 0),
  (22, 'unapproved', 0), (23, 'banned', 0), (24, 'shadowbanned', 0),
  (25, 'deleted', 0), (26, 'incognito', 0)
)
SELECT cases.*, batch, gen_random_uuid() AS uid,
       (left(batch, 32) || lpad(n::text, 4, '0'))::uuid AS pid,
       'DiscoveryFixture-' || batch AS sect,
       CASE WHEN label IN ('viewer','same_gender') THEN 'male' ELSE 'female' END AS gender,
       CASE WHEN label = 'private' THEN away ELSE home END AS city_id
FROM cases CROSS JOIN run;

-- Mark every synthetic identity before creating an eligible profile. The
-- availability trigger then skips notification fan-out for the entire batch.
INSERT INTO auth.users(id, role, aud) SELECT uid, 'authenticated', 'authenticated' FROM members;
INSERT INTO public.test_fixture_batches(batch_id, fixture_kind, requested_count, target_project_ref)
  SELECT batch, 'discovery_profiles', count(*), 'ykmgkrveucslglxvcyss' FROM members GROUP BY batch;
INSERT INTO public.test_fixture_members(batch_id, user_id, fixture_index, gender)
  SELECT batch, uid, n, gender FROM members;
INSERT INTO public.users(id, gender, country_code, onboarding_completed, subscription_status,
                         subscription_expires_at, is_banned, is_shadowbanned, deleted_at)
  SELECT uid, gender, 'IN', label <> 'unfinished',
         CASE WHEN label IN ('incognito','private') THEN 'active' ELSE 'none' END,
         CASE WHEN label IN ('incognito','private') THEN now() + interval '1 hour' END,
         label = 'banned', label = 'shadowbanned', CASE WHEN label = 'deleted' THEN now() END
  FROM members;
INSERT INTO public.profiles(id, user_id, first_name, last_name, date_of_birth, gender, city_id,
                            country_code, sect, visibility, onboarding_completed, approved_at,
                            last_active_at, photo_privacy)
  SELECT pid, uid, 'Discovery', 'Fixture',
         current_date - make_interval(years => CASE WHEN label = 'private' THEN 40 ELSE 28 END),
         gender, city_id, 'IN', sect,
         CASE WHEN label IN ('suspended','deactivated') THEN label ELSE 'visible' END,
         label <> 'unfinished', CASE WHEN label <> 'unapproved' THEN now() - interval '180 days' END,
         now() - days_away * interval '1 day',
         CASE WHEN label = 'private' THEN 'request_only' ELSE 'public' END
  FROM members;

-- The photo trigger recomputes static rank. Offset its existing recency
-- points through the normal penalty input before it fires. No triggers are
-- disabled. The paired candidates have identical feed inputs except activity.
UPDATE public.user_glicko_ratings g
SET casual_penalty = (private.profile_rank_breakdown(p)->>'recency')::integer
FROM members m JOIN public.profiles p ON p.id = m.pid
WHERE g.user_id = m.uid AND m.label IN ('recent_a','recent_b','day31','day91');

INSERT INTO public.photos(profile_id, storage_path, order_index, status, admin_approved,
                          nsfw_cleared, moderation_status, blurhash)
  SELECT pid, uid || '/main.jpg', 0,
         CASE label WHEN 'rejected' THEN 'rejected' WHEN 'removing' THEN 'deletion_pending'
              ELSE 'active' END,
         label <> 'rejected', label <> 'rejected',
         CASE WHEN label = 'rejected' THEN 'rejected' ELSE 'approved' END, 'fixture'
  FROM members WHERE label NOT IN ('no_photo','secondary_only');
INSERT INTO public.photos(profile_id, storage_path, order_index, status, admin_approved,
                          nsfw_cleared, moderation_status)
  SELECT pid, uid || '/extra.jpg', 1, 'active', true, true, 'approved'
  FROM members WHERE label IN ('secondary_only','rejected');
INSERT INTO public.blocks(blocker_id, blocked_id)
  SELECT CASE WHEN m.label = 'blocked' THEN v.uid ELSE m.uid END,
         CASE WHEN m.label = 'blocked' THEN m.uid ELSE v.uid END
  FROM members v CROSS JOIN members m WHERE v.label = 'viewer' AND m.label IN ('blocked','blocked_by');
INSERT INTO public.reports(reporter_id, reported_user_id, reason)
  SELECT v.uid, m.uid, 'other' FROM members v CROSS JOIN members m
  WHERE v.label = 'viewer' AND m.label = 'reported';
INSERT INTO private.premium_privacy_settings(user_id, incognito_requested, entitlement_active, entitlement_expires_at)
  SELECT uid, true, true, now() + interval '1 hour' FROM members WHERE label = 'incognito';

DO $setup$
BEGIN
  IF NOT (SELECT count(*) = 4 AND count(DISTINCT p.static_rank_score) = 1
          FROM members m JOIN public.profiles p ON p.id = m.pid
          WHERE m.label IN ('recent_a','recent_b','day31','day91')) THEN
    RAISE EXCEPTION 'Cannot isolate live activity ranking without four equal stored scores';
  END IF;
END $setup$;

GRANT SELECT ON members TO authenticated;
GRANT INSERT ON t_results TO authenticated;
SET LOCAL ROLE authenticated;
CREATE FUNCTION pg_temp.sign_in(who text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE member_id uuid;
BEGIN
  SELECT uid INTO STRICT member_id FROM members WHERE label = who;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', member_id, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', member_id::text, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
END $$;

CREATE FUNCTION pg_temp.page(filters jsonb DEFAULT '{}', page_size integer DEFAULT 20,
                             after_card jsonb DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE response jsonb;
BEGIN
  SELECT public.get_discovery_feed_page(auth.uid(), (after_card->>'rank_score')::float8,
      (after_card->>'profile_id')::uuid, page_size,
      filters || jsonb_build_object('sect', sect), after_card IS NULL)
    INTO STRICT response FROM members WHERE uid = auth.uid();
  -- Fresh accounts can have no member revision until their first interaction.
  IF after_card IS NULL AND (SELECT label = 'viewer' FROM members WHERE uid = auth.uid())
      AND nullif(response->>'revision_token', '') IS NULL THEN
    RAISE EXCEPTION 'Missing revision for viewer with block and report history';
  END IF;
  IF jsonb_typeof(response->'rows') IS DISTINCT FROM 'array'
     OR EXISTS (SELECT FROM jsonb_array_elements(response->'rows') card
                WHERE NOT EXISTS (SELECT FROM members WHERE uid = (card->>'user_id')::uuid
                                  AND pid = (card->>'profile_id')::uuid)) THEN
    RAISE EXCEPTION 'Invalid page or card outside the fixture batch';
  END IF;
  RETURN response->'rows';
END $$;

CREATE FUNCTION pg_temp.labels(cards jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT ARRAY(SELECT m.label FROM jsonb_array_elements(cards) WITH ORDINALITY AS f(card, pos)
               JOIN members m ON m.pid = (card->>'profile_id')::uuid ORDER BY pos);
$$;

DO $test$
DECLARE
  cards jsonb;
  names text[];
  one_card jsonb;
  cursor_card jsonb;
  paged jsonb := '[]';
  who text;
BEGIN
  PERFORM pg_temp.sign_in('viewer');
  PERFORM pg_temp.ok('Eligible member is visible before pausing',
    'manual' = ANY(pg_temp.labels(pg_temp.page())));
  PERFORM pg_temp.sign_in('manual');
  PERFORM pg_temp.ok('A member can manually pause', (SELECT is_paused FROM public.set_profile_pause(true)));
  PERFORM pg_temp.ok('A paused member cannot browse', pg_temp.page() = '[]');
  PERFORM pg_temp.sign_in('viewer');
  cards := pg_temp.page();
  names := pg_temp.labels(cards);
  PERFORM pg_temp.ok('Manually paused profile stays hidden', NOT 'manual' = ANY(names));
  PERFORM pg_temp.ok('31, 91 and 120 days away and unknown activity remain eligible',
    names @> ARRAY['day31','day91','private','unknown']);
  PERFORM pg_temp.ok('Private main photo qualifies without exposing the path or blurhash', EXISTS (
    SELECT FROM jsonb_array_elements(cards) card JOIN members m ON m.pid = (card->>'profile_id')::uuid
    WHERE m.label = 'private' AND card->>'photo_privacy' = 'request_only'
      AND card->>'photo_url' IS NULL AND card->>'blurhash' IS NULL AND (card->>'photo_count')::int = 1));
  PERFORM pg_temp.ok('Profiles with missing, secondary-only, rejected or removing photos stay hidden',
    NOT names && ARRAY['no_photo','secondary_only','rejected','removing']);
  PERFORM pg_temp.ok('Self, same gender, either block direction and reported profiles stay hidden',
    NOT names && ARRAY['viewer','same_gender','blocked','blocked_by','reported']);
  PERFORM pg_temp.ok('Restricted, deleted, incomplete, unapproved and incognito profiles stay hidden',
    NOT names && ARRAY['suspended','deactivated','unfinished','unapproved','banned','shadowbanned','deleted','incognito']);
  PERFORM pg_temp.ok('Both active profiles outrank both stale profiles despite opposing UUID order', (
    SELECT count(*) = 4 AND max(pos) FILTER (WHERE m.days_away = 3) < min(pos) FILTER (WHERE m.days_away > 30)
      AND min((card->>'rank_score')::float8) FILTER (WHERE m.days_away = 3)
          > max((card->>'rank_score')::float8) FILTER (WHERE m.days_away > 30)
    FROM jsonb_array_elements(cards) WITH ORDINALITY AS f(card, pos)
    JOIN members m ON m.pid = (card->>'profile_id')::uuid
    WHERE m.label IN ('recent_a','recent_b','day31','day91')));

  -- A page of one forces the cursor through both equal and different scores.
  FOR i IN 1..jsonb_array_length(cards) LOOP
    one_card := pg_temp.page('{}', 1, cursor_card);
    EXIT WHEN jsonb_array_length(one_card) <> 1;
    paged := paged || one_card;
    cursor_card := one_card->0;
  END LOOP;
  PERFORM pg_temp.ok('Score and profile ID cursor returns every card once and then stops',
    jsonb_array_length(cards) = 8 AND paged = cards AND pg_temp.page('{}', 1, cursor_card) = '[]'
    AND array_position(names, 'recent_b') + 1 = array_position(names, 'recent_a'));

  names := pg_temp.labels(pg_temp.page('{"active_recently":true}'));
  PERFORM pg_temp.ok('Recent-only includes day 13 and excludes day 15 and unknown activity',
    cardinality(names) = 3 AND names @> ARRAY['recent_a','recent_b','day13']);
  PERFORM pg_temp.ok('A free state search finds the 120-day profile',
    pg_temp.labels(pg_temp.page('{"state_name":"Karnataka"}')) = ARRAY['private']);
  PERFORM pg_temp.ok('Age filters find the 120-day profile',
    pg_temp.labels(pg_temp.page('{"age_min":39,"age_max":41}')) = ARRAY['private']);
  names := pg_temp.labels(pg_temp.page('{"location_scope":"same_city"}'));
  PERFORM pg_temp.ok('Same city still includes stale local profiles and excludes other states',
    cardinality(names) = 7 AND names @> ARRAY['day31','day91'] AND NOT 'private' = ANY(names));
  PERFORM pg_temp.ok('Free verified-only excludes unverified profiles',
    pg_temp.page('{"verified_only":true}') = '[]');
  PERFORM pg_temp.ok('Access grants filters without upgrading free viewers',
    (SELECT allowed AND tier = 'free' FROM public.get_discovery_filter_access()));
  PERFORM pg_temp.ok('Free radius returns local cards only',
    cardinality(pg_temp.labels(pg_temp.page('{"location_scope":"radius","max_distance_km":50}'))) = 7);
  PERFORM pg_temp.ok('Free guardian filter', pg_temp.page('{"trust_filter":"guardian"}') = '[]');
  PERFORM pg_temp.ok('Free photo verification filter', pg_temp.page('{"trust_filter":"photo"}') = '[]');
  PERFORM pg_temp.ok('Free active week', cardinality(pg_temp.labels(pg_temp.page('{"active_days":7}'))) = 2);
  PERFORM pg_temp.ok('Free active fortnight', cardinality(pg_temp.labels(pg_temp.page('{"active_days":14}'))) = 3);
  PERFORM pg_temp.ok('Free active month excludes unknown and day 31',
    cardinality(pg_temp.labels(pg_temp.page('{"active_days":30}'))) = 4);
  PERFORM pg_temp.ok('Free browsing matches the installed Discovery version', public.profile_view_daily_limit(auth.uid()) = CASE WHEN to_regprocedure('public.record_discovery_progress(uuid,text)') IS NULL THEN 15 ELSE 2147483647 END);
  PERFORM pg_temp.sign_in('private');
  PERFORM pg_temp.ok('Premium still has correct access and tier',
    (SELECT allowed AND tier = 'premium' FROM public.get_discovery_filter_access()));
  names := pg_temp.labels(pg_temp.page());
  PERFORM pg_temp.ok('A valid private main photo allows browsing in the other direction',
    cardinality(names) = 2 AND names @> ARRAY['viewer','same_gender']);
  PERFORM pg_temp.ok('Premium verified-only filter excludes unverified profiles',
    pg_temp.page('{"verified_only":true}') = '[]');

  PERFORM pg_temp.sign_in('manual');
  PERFORM pg_temp.ok('Eligible member can resume', (SELECT NOT is_paused FROM public.set_profile_pause(false)));
  PERFORM pg_temp.sign_in('viewer');
  PERFORM pg_temp.ok('Resumed member is visible again', 'manual' = ANY(pg_temp.labels(pg_temp.page())));
  FOREACH who IN ARRAY ARRAY['no_photo','secondary_only','rejected','removing'] LOOP
    PERFORM pg_temp.sign_in(who);
    PERFORM pg_temp.ok('Viewer needs a valid main photo - ' || who, pg_temp.page() = '[]');
    PERFORM public.set_profile_pause(true);
    BEGIN
      PERFORM public.set_profile_pause(false);
      PERFORM pg_temp.ok('Resume needs a valid main photo - ' || who, false);
    EXCEPTION WHEN raise_exception THEN
      PERFORM pg_temp.ok('Resume needs a valid main photo - ' || who, SQLERRM ILIKE '%primary photo%');
    END;
  END LOOP;
END $test$;
RESET ROLE;

-- Move the same two profiles across each live activity boundary. At each
-- cutoff the stored quality scores tie, and the older profile has the
-- winning UUID. Ranking must use exact time while cards expose only 5 minutes.
DO $boundaries$
DECLARE
  days integer;
  cutoff timestamptz;
  cards jsonb;
  rounded boolean := true;
BEGIN
  FOREACH days IN ARRAY ARRAY[1, 7, 30, 90] LOOP
    cutoff := now() - days * interval '1 day';
    UPDATE public.profiles p
    SET last_active_at = CASE m.label WHEN 'recent_a' THEN cutoff ELSE cutoff - interval '1 second' END
    FROM members m WHERE m.pid = p.id AND m.label IN ('recent_a','recent_b');
    IF NOT (SELECT count(*) = 2 AND count(DISTINCT p.static_rank_score) = 1
            FROM members m JOIN public.profiles p ON p.id = m.pid
            WHERE m.label IN ('recent_a','recent_b')) THEN
      RAISE EXCEPTION 'Unequal stored scores at the % day cutoff', days;
    END IF;
    SET LOCAL ROLE authenticated;
    PERFORM pg_temp.sign_in('viewer');
    cards := pg_temp.page();
    RESET ROLE;
    PERFORM pg_temp.ok(format('Rank drops one second past the %s-day cutoff', days), (
      SELECT count(*) = 2 AND array_agg(m.label ORDER BY pos) = ARRAY['recent_a','recent_b']
        AND max((card->>'rank_score')::float8) FILTER (WHERE m.label = 'recent_a')
            > max((card->>'rank_score')::float8) FILTER (WHERE m.label = 'recent_b')
      FROM jsonb_array_elements(cards) WITH ORDINALITY AS f(card, pos)
      JOIN members m ON m.pid = (card->>'profile_id')::uuid
      WHERE m.label IN ('recent_a','recent_b')));
    rounded := rounded AND NOT EXISTS (
      SELECT FROM jsonb_array_elements(cards) card
      JOIN public.profiles p ON p.id = (card->>'profile_id')::uuid
      WHERE (card->>'last_active_at')::timestamptz IS DISTINCT FROM
            date_bin(interval '5 minutes', p.last_active_at, timestamptz '2000-01-01 00:00:00+00')
    );
  END LOOP;
  PERFORM pg_temp.ok('Activity shown on cards stays rounded to five minutes', rounded);
END $boundaries$;

-- A boost is a live ranking input. It must never change what a viewer can see.
DO $boost$
DECLARE
  original jsonb;
  promoted jsonb;
  target uuid := (SELECT pid FROM members WHERE label = 'private');
  target_card jsonb;
  previous_score float8;
BEGIN
  SET LOCAL ROLE authenticated;
  PERFORM pg_temp.sign_in('viewer');
  original := pg_temp.page();
  RESET ROLE;
  SELECT (c->>'rank_score')::float8 INTO STRICT previous_score
  FROM jsonb_array_elements(original) c WHERE (c->>'profile_id')::uuid = target;
  UPDATE public.profiles SET is_boosted = true, boost_expires_at = now() + interval '1 second'
  WHERE id IN (SELECT pid FROM members WHERE label IN ('private','blocked','incognito'));
  SET LOCAL ROLE authenticated;
  promoted := pg_temp.page();
  RESET ROLE;
  SELECT c INTO STRICT target_card FROM jsonb_array_elements(promoted) c
    WHERE (c->>'profile_id')::uuid = target;
  PERFORM pg_temp.ok('Active boost adds exactly 15 points',
    abs((target_card->>'rank_score')::float8 - previous_score - 15) < 1e-8);
  PERFORM pg_temp.ok('Boost leaves private photos and hidden accounts protected',
    target_card->>'photo_url' IS NULL AND target_card->>'blurhash' IS NULL AND
    NOT pg_temp.labels(promoted) && ARRAY['blocked','incognito']);
  UPDATE public.profiles SET boost_expires_at = now() WHERE id = target;
  SET LOCAL ROLE authenticated;
  PERFORM pg_temp.ok('Boost ends at the exact expiry and restores the original page',
    pg_temp.page() = original);
  RESET ROLE;
  UPDATE public.profiles SET is_boosted = false, boost_expires_at = NULL
  WHERE id IN (SELECT pid FROM members WHERE label IN ('private','blocked','incognito'));
END $boost$;

-- Compare each cutoff with a second outside. Joining uses profile creation,
-- independent of last login and a subsequent edit or approval.
UPDATE public.profiles p SET
  last_active_at = now() - interval '1 day',
  created_at = now() - CASE label WHEN 'recent_a' THEN interval '7 days'
    WHEN 'recent_b' THEN interval '7 days 1 second'
    WHEN 'day13' THEN interval '30 days' ELSE interval '30 days 1 second' END,
  marriage_timeline = CASE WHEN label = 'recent_a' THEN '6_months' ELSE '1_year' END,
  willing_to_relocate = CASE WHEN label = 'recent_a' THEN 'yes' ELSE 'open_to_discussion' END,
  mother_tongue = 'Urdu', community = 'Ansari', living_expectation = 'separate'
FROM members m WHERE p.id=m.pid AND m.label IN ('recent_a','recent_b','day13','day15');
UPDATE public.profiles p SET created_at = now() - interval '180 days'
FROM members m WHERE p.id=m.pid AND m.label NOT IN ('recent_a','recent_b','day13','day15');
SET LOCAL ROLE authenticated;
DO $filters$
DECLARE
  criteria jsonb := '{"marriage_timeline":"6_months","willing_to_relocate":"yes","mother_tongue":"Urdu","community":"Ansari","living_expectation":"separate","joined_days":7,"active_days":30}';
  bad jsonb;
BEGIN
  PERFORM pg_temp.sign_in('viewer');
  PERFORM pg_temp.ok('Joined in last week includes day 7 only',
    pg_temp.labels(pg_temp.page('{"joined_days":7}')) = ARRAY['recent_a']);
  PERFORM pg_temp.ok('Joined in last month includes day 30',
    cardinality(pg_temp.labels(pg_temp.page('{"joined_days":30}'))) = 3);
  PERFORM pg_temp.ok('Free timeline narrows results',
    pg_temp.labels(pg_temp.page('{"marriage_timeline":"6_months"}')) = ARRAY['recent_a']);
  PERFORM pg_temp.ok('Relocation keeps discussion distinct from yes',
    cardinality(pg_temp.labels(pg_temp.page('{"willing_to_relocate":"open_to_discussion"}'))) = 3);
  PERFORM pg_temp.ok('Free combined search respects both windows and formerly paid filters',
    pg_temp.labels(pg_temp.page(criteria)) = ARRAY['recent_a']);
  PERFORM pg_temp.ok('No accidental widening on empty combined search',
    pg_temp.page(criteria || '{"willing_to_relocate":"no"}'::jsonb) = '[]');
  PERFORM public.record_discovery_inventory(criteria,true,true);
  FOREACH bad IN ARRAY ARRAY['{"active_days":6}'::jsonb,'{"joined_days":14}'::jsonb,
    '{"city_id":"bad"}'::jsonb,'{"trust_filter":"invalid"}'::jsonb] LOOP
    BEGIN
      PERFORM pg_temp.page(bad);
      PERFORM pg_temp.ok('Reject '||bad::text,false);
    EXCEPTION WHEN invalid_parameter_value THEN
      PERFORM pg_temp.ok('Reject '||bad::text,true);
    END;
  END LOOP;
END $filters$;
RESET ROLE;
SELECT pg_temp.ok('Availability notifications keep the saved search windows', EXISTS (
  SELECT FROM private.discovery_notification_state ns JOIN members m ON ns.user_id=m.uid
  WHERE m.label='viewer' AND ns.filters @> '{"active_days":30,"joined_days":7,"marriage_timeline":"6_months","willing_to_relocate":"yes"}'
));

-- Exercise both directions with a positive trust result. Only synthetic
-- fixture profiles change and the whole transaction is rolled back.
UPDATE public.profiles p SET photo_verified_at = now(), photo_verification_paused_at = NULL,
    guardian_user_id = (SELECT uid FROM members WHERE label = 'unapproved')
FROM members m WHERE m.pid = p.id AND m.label IN ('private','viewer');
SET LOCAL ROLE authenticated;
DO $trust$
DECLARE
  cards jsonb;
  viewer_criteria jsonb;
BEGIN
  PERFORM pg_temp.sign_in('viewer');
  FOREACH viewer_criteria IN ARRAY ARRAY['{"trust_filter":"photo"}'::jsonb,'{"trust_filter":"guardian"}'::jsonb] LOOP
    cards := pg_temp.page(viewer_criteria);
    PERFORM pg_temp.ok('Free male finds only the private trust fixture for ' || viewer_criteria::text,
      pg_temp.labels(cards) = ARRAY['private'] AND cards->0->>'photo_url' IS NULL
      AND cards->0->>'blurhash' IS NULL);
  END LOOP;
  PERFORM pg_temp.sign_in('recent_a');
  PERFORM pg_temp.ok('Free female has filter access without Premium',
    (SELECT allowed AND tier = 'free' FROM public.get_discovery_filter_access()));
  PERFORM pg_temp.ok('Free female combines radius and photo verification',
    pg_temp.labels(pg_temp.page('{"location_scope":"radius","max_distance_km":50,"trust_filter":"photo"}')) = ARRAY['viewer']);
  PERFORM pg_temp.ok('Free female combines guardian and recent activity',
    pg_temp.labels(pg_temp.page('{"trust_filter":"guardian","active_days":7}')) = ARRAY['viewer']);
  PERFORM pg_temp.ok('Joining and activity are independent for free female viewers',
    pg_temp.page('{"active_days":7,"joined_days":30}') = '[]');
  PERFORM pg_temp.ok('Women have the same browsing access as men',public.profile_view_daily_limit(auth.uid()) = CASE WHEN to_regprocedure('public.record_discovery_progress(uuid,text)') IS NULL THEN 15 ELSE 2147483647 END);
END $trust$;
RESET ROLE;

SELECT pg_temp.ok('Fixtures queued no Discovery notifications', NOT EXISTS (
  SELECT FROM private.discovery_availability_events e JOIN members m ON m.uid = e.candidate_user_id
));
SELECT '1..' || count(*) FROM t_results;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM t_results ORDER BY n;
SELECT n, ok, name FROM t_results ORDER BY n;
ROLLBACK;
