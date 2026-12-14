-- Bound recurring work without altering member eligibility or daily view limits.
SET LOCAL lock_timeout = '4s';

-- Keep failures and infrequent schedules for the existing 14 days. A frequent
-- job must have a newer successful run before any older success is pruned.
-- The dashboard and staff alerts only count failures over the last 24 hours.
-- The separate 30-day private worker ledger remains untouched.
CREATE FUNCTION private.prune_cron_successes()
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  removed bigint;
BEGIN
  WITH frequent AS MATERIALIZED (
    SELECT jobid FROM cron.job_run_details
    WHERE status = 'succeeded' AND end_time >= now() - interval '72 hours'
    GROUP BY jobid HAVING count(*) >= 12
  )
  DELETE FROM cron.job_run_details d USING frequent f
  WHERE d.jobid = f.jobid AND d.status = 'succeeded'
    AND d.end_time < now() - interval '72 hours';
  GET DIAGNOSTICS removed = ROW_COUNT;
  RETURN removed;
END;
$$;
REVOKE ALL ON FUNCTION private.prune_cron_successes() FROM PUBLIC, anon, authenticated, service_role;

DO $cleanup$
DECLARE
  old_fn text := pg_get_functiondef('private.cleanup_operational_history()'::regprocedure);
  anchor text := 'GET DIAGNOSTICS v_cron = ROW_COUNT;';
BEGIN
  IF array_length(string_to_array(old_fn, anchor), 1) <> 2 THEN
    RAISE EXCEPTION 'Unexpected history cleanup function';
  END IF;
  EXECUTE replace(old_fn, anchor, anchor || E'\n  v_cron := v_cron + private.prune_cron_successes();');
END $cleanup$;

-- Give each polygon its own identity. One municipality may have many
-- polygons, so a unique constraint on town_code would lose valid parts.
ALTER TABLE private.india_municipal_areas
  ADD COLUMN area_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY;

-- Cover joins and foreign-key lookups on paths that grow with members.
-- Keep the existing partial indexes for live candidates and active calls.
CREATE INDEX profiles_city_id_fk_idx ON public.profiles (city_id);
CREATE INDEX users_onboarding_city_id_fk_idx ON public.users (onboarding_city_id);
CREATE INDEX profiles_photo_submission_fk_idx ON public.profiles (photo_verification_submission_id);
CREATE INDEX photo_submissions_user_fk_idx ON public.photo_verification_submissions (user_id);
CREATE INDEX photo_submissions_photo_fk_idx ON public.photo_verification_submissions (primary_photo_id);
CREATE INDEX call_jobs_plan_fk_idx ON private.call_jobs (plan_id);
CREATE INDEX call_plans_match_fk_idx ON private.call_plans (match_id);
CREATE INDEX message_reports_match_fk_idx ON public.message_reports (match_id);
CREATE INDEX call_pair_prefs_other_fk_idx ON private.call_pair_prefs (other_user_id);

-- Score all thirteen criteria against one preference row. Keep the same
-- null treatment, weights, half-up rounding and fallback for missing prefs.
CREATE OR REPLACE FUNCTION public.directional_preference_score(p_seeker_profile_id uuid, p_candidate_profile_id uuid)
RETURNS double precision LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = '' SET plan_cache_mode = force_generic_plan AS $score$
BEGIN
  RETURN (
    WITH data AS (
      SELECT
        seeker.sect AS seeker_sect,
        seeker.deen_level AS seeker_deen,
        candidate.date_of_birth AS candidate_dob,
        candidate.sect AS candidate_sect,
        candidate.deen_level AS candidate_deen,
        candidate.education_rank AS candidate_education,
        candidate.mother_tongue AS candidate_mother_tongue,
        candidate.community AS candidate_community,
        candidate.height_cm AS candidate_height,
        candidate.marriage_timeline AS candidate_timeline,
        candidate.willing_to_relocate AS candidate_relocation,
        candidate.living_expectation AS candidate_living,
        candidate.previously_married AS candidate_marital_status,
        candidate.children_count AS candidate_children,
        prefs.*
      FROM public.profiles seeker
      JOIN public.profile_preferences prefs ON prefs.profile_id = seeker.id
      JOIN public.profiles candidate ON candidate.id = p_candidate_profile_id
      WHERE seeker.id = p_seeker_profile_id
    )
    SELECT coalesce(
      round((100.0 * sum(CASE WHEN specified AND matched THEN weight ELSE 0 END)
        / nullif(sum(CASE WHEN specified THEN weight ELSE 0 END), 0))::numeric, 1),
      50.0
    )::double precision
    FROM data CROSS JOIN LATERAL (VALUES
        (22::double precision,
          preferred_age_min IS NOT NULL AND preferred_age_max IS NOT NULL,
          extract(year FROM age(candidate_dob))
            BETWEEN preferred_age_min AND preferred_age_max),
        (14,
          coalesce(nullif(lower(sect_preference), ''), 'any')
            NOT IN ('any', 'no preference'),
          CASE
            WHEN lower(sect_preference) = 'same as mine' THEN
              lower(coalesce(candidate_sect, '')) = lower(coalesce(seeker_sect, ''))
            ELSE
              lower(coalesce(candidate_sect, '')) = lower(coalesce(sect_preference, ''))
          END),
        (14,
          coalesce(nullif(lower(deen_preference), ''), 'any')
            NOT IN ('any', 'no preference'),
          CASE
            WHEN lower(deen_preference) = 'same as mine' THEN
              lower(coalesce(candidate_deen, '')) = lower(coalesce(seeker_deen, ''))
            ELSE
              lower(coalesce(candidate_deen, '')) = lower(coalesce(deen_preference, ''))
          END),
        (10,
          min_education_rank IS NOT NULL AND min_education_rank > 1,
          coalesce(candidate_education, 0) >= min_education_rank),
        (7,
          coalesce(cardinality(preferred_mother_tongue), 0) > 0,
          candidate_mother_tongue = ANY(preferred_mother_tongue)),
        (6,
          coalesce(cardinality(preferred_community), 0) > 0,
          candidate_community = ANY(preferred_community)),
        (6,
          preferred_height_min IS NOT NULL OR preferred_height_max IS NOT NULL,
          (preferred_height_min IS NULL
            OR coalesce(candidate_height, 0) >= preferred_height_min)
          AND (preferred_height_max IS NULL
            OR coalesce(candidate_height, 999) <= preferred_height_max)),
        (5,
          coalesce(preferred_marriage_timeline, 'no_preference') <> 'no_preference',
          candidate_timeline = preferred_marriage_timeline),
        (5,
          coalesce(preferred_relocation, 'no_preference') <> 'no_preference',
          candidate_relocation = preferred_relocation),
        (5,
          coalesce(preferred_living_expectation, 'no_preference') <> 'no_preference',
          candidate_living = preferred_living_expectation),
        (3,
          candidate_marital_status = 'divorced',
          coalesce(open_to_divorced, false)),
        (2,
          candidate_marital_status = 'widowed',
          coalesce(open_to_widowed, false)),
        (1,
          coalesce(candidate_children, 0) > 0,
          coalesce(open_to_has_children, false))
    ) AS criteria(weight, specified, matched)
  );
END $score$;

-- The cursor already applies before the daily view window. Do not calculate
-- it again outside the window. Strip ordinality in the first aggregation.
DO $feed$
DECLARE
  feed text := replace(pg_get_functiondef('public.get_discovery_feed(uuid,double precision,uuid,integer,jsonb)'::regprocedure), chr(13), '');
  page_fn text := replace(pg_get_functiondef('public.get_discovery_feed_page(uuid,double precision,uuid,integer,jsonb,boolean)'::regprocedure), chr(13), '');
  old_tail text := $tail$ AND (p_cursor_score IS NULL
    OR r.recommendation_score < p_cursor_score
    OR (
      r.recommendation_score = p_cursor_score
      AND r.profile_id < p_cursor_id
    )
  ) ORDER BY r.recommendation_score$tail$;
  old_unpack text := $unpack$  SELECT coalesce(jsonb_agg(row_value - 'ordinality' ORDER BY position), '[]'::jsonb)
  INTO v_rows
  FROM jsonb_array_elements(v_rows) WITH ORDINALITY AS item(row_value, position);$unpack$;
BEGIN
  IF strpos(feed, old_tail) = 0
    OR strpos(feed, 'WHERE p_cursor_score IS NULL OR ranked.recommendation_score < p_cursor_score OR (ranked.recommendation_score = p_cursor_score AND ranked.profile_id < p_cursor_id)') = 0
    OR strpos(page_fn, old_unpack) = 0 OR strpos(page_fn,'to_jsonb(feed) ORDER BY feed.ordinality') = 0 THEN
    RAISE EXCEPTION 'Unexpected discovery pagination implementation';
  END IF;
  feed := replace(feed, old_tail, ' ORDER BY r.recommendation_score');
  EXECUTE feed;
  page_fn := replace(page_fn, old_unpack, '');
  EXECUTE replace(page_fn,'to_jsonb(feed) ORDER BY feed.ordinality',
    $agg$to_jsonb(feed) - 'ordinality' ORDER BY feed.ordinality$agg$);
END $feed$;

-- Capture an alert separately from delivery. Normal installations keep
-- NULL as the default and still dispatch to the mail provider immediately.
-- Only the staging setup script can opt into inbox-only testing.
ALTER TABLE private.staff_alert_emails ADD COLUMN sandboxed_at timestamptz,
  ADD CONSTRAINT staff_sandbox_never_sent CHECK
    (sandboxed_at IS NULL OR (sent_at IS NULL AND claimed_at IS NULL));
COMMENT ON COLUMN private.staff_alert_emails.sandboxed_at IS
  'Retained for staging inspection. No delivery attempted and never replayed.';

CREATE FUNCTION private.queue_staff_alert_email(p_key text, p_message text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  held timestamptz;
BEGIN
  INSERT INTO private.staff_alert_emails(alert_key, message) VALUES (p_key, p_message)
  RETURNING sandboxed_at INTO held;
  IF held IS NULL THEN
    PERFORM private.invoke_edge_worker('staff-alert-email', 'staff_alert_email_worker');
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION private.queue_staff_alert_email(text,text)
  FROM PUBLIC, anon, authenticated, service_role;

-- Keep alert deduplication, staff inbox, role checks, backoff, leases and
-- retention as installed. Every path must agree on which items are deliverable.
-- Migration 283 has different line breaks in Git and on hosted databases.
-- Accept only the known statements and require one occurrence across variants.
DO $mail$
DECLARE
  change record;
  original text;
  matched text;
  occurrences integer;
BEGIN
  FOR change IN SELECT * FROM (VALUES
    ('private.notify_staff(text,text,uuid,text)',
     ARRAY[$old$INSERT INTO private.staff_alert_emails(alert_key, message)
    VALUES (p_email_key, left(p_message, 2000));
    PERFORM private.invoke_edge_worker('staff-alert-email', 'staff_alert_email_worker');$old$],
     'PERFORM private.queue_staff_alert_email(p_email_key, left(p_message, 2000));'),
    ('private.set_operational_alert(text,text,bigint,boolean)',
     ARRAY[$old$INSERT INTO private.staff_alert_emails(alert_key, message) VALUES (p_key, left(p_message, 2000));
    PERFORM private.invoke_edge_worker('staff-alert-email', 'staff_alert_email_worker');$old$,
     $old$INSERT INTO private.staff_alert_emails(alert_key, message)
    VALUES (p_key, left(p_message, 2000));
    PERFORM private.invoke_edge_worker(
      'staff-alert-email',
      'staff_alert_email_worker'
    );$old$],
     'PERFORM private.queue_staff_alert_email(p_key, left(p_message, 2000));'),
    ('public.claim_staff_alert_emails(integer)',
     ARRAY['WHERE q.sent_at IS NULL AND q.attempts < 5',
           E'WHERE q.sent_at IS NULL\n      AND q.attempts < 5'],
     'WHERE q.sandboxed_at IS NULL AND q.sent_at IS NULL AND q.attempts < 5'),
    ('public.complete_staff_alert_email(bigint,boolean,text)',
     ARRAY['WHERE id = p_id;'], 'WHERE id = p_id AND sandboxed_at IS NULL;'),
    ('private.retry_staff_alert_emails()',
     ARRAY['WHERE sent_at IS NULL AND attempts < 5',
           E'WHERE sent_at IS NULL\n      AND attempts < 5'],
     'WHERE sandboxed_at IS NULL AND sent_at IS NULL AND attempts < 5'),
    ('private.capture_staff_deadline_alerts()',
     ARRAY['WHERE e.sent_at IS NULL AND (e.attempts >= 5'],
     'WHERE e.sandboxed_at IS NULL AND e.sent_at IS NULL AND (e.attempts >= 5')
  ) AS patches(signature, variants, after_text)
  LOOP
    original := replace(pg_get_functiondef(change.signature::regprocedure), chr(13), '');
    SELECT min(fragment), coalesce(sum(cardinality(string_to_array(original, fragment)) - 1), 0)
    INTO matched, occurrences
    FROM unnest(change.variants) AS parts(fragment)
    WHERE strpos(original, fragment) > 0;
    IF occurrences <> 1 THEN
      RAISE EXCEPTION 'Unexpected staff alert function %', change.signature;
    END IF;
    EXECUTE replace(original, matched, change.after_text);
  END LOOP;
END $mail$;
