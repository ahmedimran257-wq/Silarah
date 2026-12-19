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
  IF configured_url IS NULL OR split_part(split_part(configured_url, '://', 2), '.', 1) <> 'ykmgkrveucslglxvcyss'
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
  (25, 'deleted', 0), (26, 'incognito', 0) UNION ALL SELECT n, 'extra_'||n,n%28 FROM generate_series(27,66) n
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
<<probe>>
DECLARE
 fresh jsonb:='{"browse_mode":"fresh"}'; again jsonb:='{"browse_mode":"revisit"}'; passed jsonb:='{"browse_mode":"passed"}';
 first_page jsonb; cursor_card jsonb; second_page jsonb; candidate uuid; other uuid; n int; view_result record;
BEGIN
 PERFORM pg_temp.sign_in('viewer');
 first_page:=pg_temp.page(fresh);
 PERFORM pg_temp.ok('Free first page contains 20 profiles',jsonb_array_length(first_page)=20);
 PERFORM pg_temp.ok('Same score, stable first page',first_page=pg_temp.page(fresh));
 PERFORM pg_temp.ok('No relationship or history on fresh account',pg_temp.page(again)='[]');
 PERFORM pg_temp.ok('Free browsing unlimited',public.profile_view_daily_limit(auth.uid())=2147483647);
 PERFORM pg_temp.ok('Free interests remain five',public.interest_daily_limit(auth.uid())=5);
 candidate:=(first_page->0->>'user_id')::uuid;
 PERFORM pg_temp.ok('A qualified first exposure persists',public.record_discovery_progress(candidate,'seen'));
 PERFORM pg_temp.ok('New cards precede history',NOT EXISTS(SELECT FROM jsonb_array_elements(pg_temp.page('{"browse_mode":"continuous"}')) a WHERE (a->>'user_id')::uuid=candidate OR (a->>'discovery_earlier')::bool));
 PERFORM pg_temp.ok('No replay on reload',NOT EXISTS(SELECT FROM jsonb_array_elements(pg_temp.page(fresh)) a WHERE (a->>'user_id')::uuid=candidate));
 PERFORM pg_temp.ok('Revisit is immediate',pg_temp.page(again)->0->>'user_id'=candidate::text);
 PERFORM pg_temp.ok('Wrong location cannot leak through history',pg_temp.page(again||'{"state_name":"Kerala"}')='[]');
 PERFORM pg_temp.ok('No impression in who viewed me',(select views_today=0 from public.get_profile_view_quota()));
 PERFORM pg_temp.ok('Decline',public.record_discovery_progress(candidate,'pass'));
 PERFORM pg_temp.ok('Stale exposure cannot undo dismissal',public.record_discovery_progress(candidate,'seen') AND pg_temp.page(again)='[]');
 PERFORM pg_temp.ok('Hidden from legacy feed',NOT EXISTS(SELECT FROM jsonb_array_elements(pg_temp.page()) a WHERE (a->>'user_id')::uuid=candidate));
 PERFORM pg_temp.ok('Can reconsider',pg_temp.page(passed)->0->>'user_id'=candidate::text);
 PERFORM pg_temp.ok('Restore',public.record_discovery_progress(candidate,'restore'));
 PERFORM pg_temp.ok('Restored into ranked position',pg_temp.page(fresh)=first_page);
 FOREACH n IN ARRAY ARRAY[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19] LOOP
   SELECT * INTO view_result FROM public.record_profile_view((first_page->n->>'user_id')::uuid,false);
   IF NOT view_result.allowed THEN RAISE EXCEPTION 'open rejected'; END IF;
 END LOOP;
 PERFORM pg_temp.ok('More than 15 unique opens',view_result.views_today=20);
 PERFORM pg_temp.ok('Repeat not duplicated',(select views_today=20 from public.record_profile_view(candidate,false)));
 PERFORM pg_temp.ok('No wall in history',(select not is_limited from public.get_profile_view_quota()));
 second_page:=pg_temp.page(fresh,20,first_page->19);
 PERFORM pg_temp.ok('Resume at next unseen, no cursor skips',second_page=pg_temp.page(fresh) AND jsonb_array_length(second_page)=20);
 PERFORM pg_temp.ok('No duplicate IDs across pages',NOT pg_temp.labels(first_page)&&pg_temp.labels(second_page));
 PERFORM pg_temp.ok('Eligible after 20 in ordinary page',jsonb_array_length(pg_temp.page())=20);
 PERFORM pg_temp.ok('History remains available',jsonb_array_length(pg_temp.page(again))=20);
 PERFORM pg_temp.sign_in('manual');
 PERFORM public.set_profile_pause(true);
 PERFORM pg_temp.sign_in('viewer');
 PERFORM pg_temp.ok('Reject self',NOT public.record_discovery_progress(auth.uid()));
 FOREACH n IN ARRAY ARRAY[10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,26] LOOP
   SELECT uid INTO other FROM members m WHERE m.n=probe.n;
   PERFORM pg_temp.ok('Reject unsafe or ineligible target '||n,NOT public.record_discovery_progress(other));
     BEGIN
       PERFORM public.record_profile_view(other,false);
       PERFORM pg_temp.ok('Refuse stale open '||n,false);
     EXCEPTION WHEN SQLSTATE 'P0001' THEN
       PERFORM pg_temp.ok('Refuse stale open '||n, SQLERRM='Profile not found');
     END;
 END LOOP;
 PERFORM pg_temp.sign_in('manual');
 PERFORM public.set_profile_pause(false);
 PERFORM pg_temp.sign_in('recent_b');
 PERFORM pg_temp.ok('Free woman unlimited with independent history',public.profile_view_daily_limit(auth.uid())=2147483647 AND pg_temp.page(again)='[]');
 PERFORM pg_temp.sign_in('private');
 PERFORM pg_temp.ok('Premium interests remain 25',public.interest_daily_limit(auth.uid())=25);
END $test$;
RESET ROLE;
UPDATE public.profiles SET last_active_at=now() WHERE user_id=(SELECT uid FROM members WHERE label='recent_a');
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('viewer');
SELECT pg_temp.ok('Activity never masquerades as profile change',NOT 'recent_a'=ANY(pg_temp.labels(pg_temp.page('{"browse_mode":"fresh"}'))));
RESET ROLE;
UPDATE public.profiles SET bio='A real profile change for this isolated test' WHERE user_id=(SELECT uid FROM members WHERE label='recent_a');
SET LOCAL ROLE authenticated;
DO $test$
DECLARE f jsonb:='{"browse_mode":"fresh"}'; page jsonb; a jsonb; candidate uuid; cursor_card jsonb; total int:=0; updated int:=0;
BEGIN
 PERFORM pg_temp.sign_in('viewer');
 LOOP
  page:=pg_temp.page(f,12,cursor_card);
  EXIT WHEN page='[]';
  FOR a IN SELECT * FROM jsonb_array_elements(page) LOOP
    candidate:=(a->>'user_id')::uuid;
    IF a->>'discovery_updated'='true' THEN updated:=updated+1;
    ELSIF updated>0 THEN RAISE EXCEPTION 'fresh behind updated'; END IF;
    PERFORM public.record_discovery_progress(candidate);
    total:=total+1; cursor_card:=a;
  END LOOP;
  IF total>50 THEN RAISE EXCEPTION 'pagination loop'; END IF;
 END LOOP;
 PERFORM pg_temp.ok('29 unseen plus one updated exactly once',total=30 AND updated=1);
 PERFORM pg_temp.ok('Nothing left to loop',pg_temp.page(f)='[]');
 PERFORM pg_temp.ok('Caught up is distinct from empty filters',(SELECT (public.get_discovery_feed_page(auth.uid(),NULL,NULL,20,f||jsonb_build_object('sect',sect))->>'caught_up')::bool FROM members WHERE uid=auth.uid()));
 PERFORM pg_temp.ok('No false caught up for empty filters', NOT (public.get_discovery_feed_page(auth.uid(),NULL,NULL,20,f||'{"state_name":"Kerala"}')->>'caught_up')::bool);
 PERFORM pg_temp.ok('Revisit available after completion',jsonb_array_length(pg_temp.page('{"browse_mode":"revisit"}'))=20);
END $test$;
-- Installed continuous mode handles an account with no unseen profiles.
DO $preview$
DECLARE mode jsonb:='{"browse_mode":"continuous"}'; page jsonb; previous jsonb; ids text[]:=ARRAY[]::text[]; labels text[]; target uuid; hidden text; candidate uuid;
BEGIN
 PERFORM pg_temp.sign_in('viewer');
 PERFORM pg_temp.ok('No new cards in this example',pg_temp.page('{"browse_mode":"fresh"}')='[]'::jsonb);
 LOOP
  page:=pg_temp.page(mode,20,previous);
  EXIT WHEN page='[]'::jsonb;
  IF EXISTS(SELECT FROM jsonb_array_elements(page) card WHERE card->>'discovery_earlier' IS DISTINCT FROM 'true') THEN RAISE EXCEPTION 'missing seen marker'; END IF;
  labels:=pg_temp.labels(page);
  IF labels && ids THEN RAISE EXCEPTION 'duplicate card in preview'; END IF;
  ids:=ids||labels; previous:=page->-1;
  IF cardinality(ids)>70 THEN RAISE EXCEPTION 'no end'; END IF;
 END LOOP;
 PERFORM pg_temp.ok('Eligible earlier cards counted',cardinality(ids)=49);
 PERFORM pg_temp.ok('No unsafe cards',NOT ids && ARRAY['blocked','blocked_by','reported','unfinished','no_photo','banned','suspended','unapproved','incognito','shadowbanned','deleted']);
 PERFORM pg_temp.ok('Location stays selected',pg_temp.page(mode||'{"state_name":"Kerala"}')='[]'::jsonb);
 hidden:=ids[1]; SELECT uid INTO target FROM members WHERE label=hidden;
 PERFORM public.record_discovery_progress(target,'pass');
 PERFORM pg_temp.ok('Hidden card stays hidden',NOT hidden=ANY(pg_temp.labels(pg_temp.page(mode))));
 PERFORM public.record_discovery_progress(target,'restore');
 PERFORM pg_temp.ok('Restoration puts card back ahead of old cards',pg_temp.labels(pg_temp.page('{"browse_mode":"fresh"}'))=ARRAY[hidden] AND (pg_temp.labels(pg_temp.page(mode)))[1]=hidden);
 PERFORM pg_temp.ok('Seamless mixed page with exactly one fresh card',(SELECT count(*) FILTER (WHERE card->>'discovery_earlier'='true')=19 AND count(*)=20 FROM jsonb_array_elements(pg_temp.page(mode)) card));
END $preview$;
RESET ROLE;
-- A brand-new viewer has three prior relationships but has not scrolled.
INSERT INTO public.matches(user_a,user_b,status)
 SELECT v.uid,m.uid,'active' FROM members v CROSS JOIN members m WHERE v.label='same_gender' AND m.label='recent_a';
SELECT pg_temp.sign_in('recent_b');
INSERT INTO public.interests(sender_id,receiver_id,status)
 SELECT m.uid,v.uid,'pending' FROM members v CROSS JOIN members m WHERE v.label='same_gender' AND m.label='recent_b';
SELECT pg_temp.sign_in('same_gender');
INSERT INTO public.profile_bookmarks(user_id,saved_user_id)
 SELECT v.uid,m.uid FROM members v CROSS JOIN members m WHERE v.label='same_gender' AND m.label='day13';
DO $relationships$
DECLARE earlier text[]; fresh text[];
BEGIN
 PERFORM pg_temp.sign_in('same_gender');
 earlier:=pg_temp.labels(pg_temp.page('{"browse_mode":"revisit"}'));
 fresh:=pg_temp.labels(pg_temp.page('{"browse_mode":"fresh"}'));
 PERFORM pg_temp.ok('Matches, pending interests and saved cards stay in revisit', earlier @> ARRAY['recent_a','recent_b','day13']);
 PERFORM pg_temp.ok('Matches, pending interests and saved cards do not repeat as new', NOT fresh && ARRAY['recent_a','recent_b','day13']);
 PERFORM pg_temp.ok('An incoming interest alone is not a view',(
 SELECT count(*)=3 AND bool_and(NOT (c ? 'discovery_earlier' OR c ? 'discovery_updated'))
 FROM jsonb_array_elements(pg_temp.page('{"browse_mode":"continuous"}',20,
  jsonb_build_object('rank_score',-256,'profile_id','ffffffff-ffff-4fff-8fff-ffffffffffff'))) c));
END $relationships$;
SELECT pg_temp.ok('No anonymous writes',NOT has_function_privilege('anon','public.record_discovery_progress(uuid,text)','execute'));
SELECT pg_temp.ok('No direct history reads',NOT has_table_privilege('authenticated','private.discovery_progress','select'));
SELECT n,ok,name FROM t_results ORDER BY n;
ROLLBACK;
