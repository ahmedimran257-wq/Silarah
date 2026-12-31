-- The candidate join already has the boost fields. Keep the rank projection
-- below the cursor filter so comparisons and sorting reuse each score. OFFSET 0
-- prevents subquery flattening without buffering another full set of cards.
DO $feed$
DECLARE
  src text := replace(pg_get_functiondef(
    'public.get_discovery_feed(uuid,double precision,uuid,integer,jsonb)'::regprocedure), chr(13), '');
  activity text := 'candidate_profile.last_active_at AS activity_at,';
  boost text := replace($old$CASE WHEN EXISTS (
            SELECT 1 FROM public.profiles boosted
            WHERE boosted.id = s.profile_id
              AND boosted.is_boosted IS TRUE
              AND boosted.boost_expires_at > now()
          ) THEN 15.0 ELSE 0.0 END$old$, chr(13), '');
  ranking text := E'FROM scored s\n  )';
BEGIN
  IF cardinality(string_to_array(src, activity)) <> 2
    OR cardinality(string_to_array(src, boost)) <> 2
    OR cardinality(string_to_array(src, ranking)) <> 2
    OR strpos(src, 'WHERE p_cursor_score IS NULL OR r.recommendation_score < p_cursor_score') = 0 THEN
    RAISE EXCEPTION 'Unexpected Discovery query before score reuse';
  END IF;
  src := replace(src, activity, activity || E'\n      ' ||
    '(candidate_profile.is_boosted IS TRUE AND candidate_profile.boost_expires_at > now()) AS live_boost,');
  src := replace(src, boost, 'CASE WHEN s.live_boost THEN 15.0 ELSE 0.0 END');
  EXECUTE replace(src, ranking, E'FROM scored s\n    OFFSET 0\n  )');
END $feed$;

-- Aggregate the bounded history once for all jobs, then fetch the last run
-- by primary key. Preserve jobs with no history and the error redaction.
CREATE OR REPLACE FUNCTION public.admin_scheduled_jobs()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin', 'moderator', 'support']) THEN
    RAISE EXCEPTION 'Staff authorization required' USING ERRCODE = '42501';
  END IF;
  RETURN jsonb_build_object(
    'jobs', coalesce((
      WITH recent AS (
        SELECT d.jobid, max(d.runid) AS last_runid,
          count(*) FILTER (WHERE d.status = 'failed'
            AND d.start_time > now() - interval '24 hours') AS failures
        FROM cron.job_run_details d
        WHERE d.runid > (SELECT coalesce(max(h.runid), 0) FROM cron.job_run_details h) - 30000
        GROUP BY d.jobid
      )
      SELECT jsonb_agg(jsonb_build_object(
        'name', j.jobname, 'schedule', j.schedule, 'active', j.active,
        'last_run_at', last.start_time, 'last_status', last.status,
        'last_error', left(CASE WHEN last.status = 'failed'
          THEN split_part(last.return_message, E'\n', 1) END, 200),
        'failures_24h', coalesce(r.failures, 0)
      ) ORDER BY coalesce(r.failures, 0) DESC, j.jobname)
      FROM cron.job j
      LEFT JOIN recent r ON r.jobid = j.jobid
      LEFT JOIN cron.job_run_details last ON last.runid = r.last_runid
    ), '[]'::jsonb),
    'active_alerts', coalesce((
      SELECT jsonb_agg(jsonb_build_object('key', s.alert_key, 'value', s.last_value,
                                          'since', s.last_alerted_at) ORDER BY s.alert_key)
      FROM private.operational_alert_state s WHERE s.is_active
    ), '[]'::jsonb)
  );
END;
$function$;
