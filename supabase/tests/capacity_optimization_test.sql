-- Run on staging or local CI. No data, mail or function overrides survive.
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '45s';
SET LOCAL request.jwt.claims = '{"role":"service_role"}';
SET LOCAL request.jwt.claim.role = 'service_role';
CREATE TEMP TABLE checks(n serial, name text, ok boolean NOT NULL);
CREATE FUNCTION pg_temp.check_it(text, boolean) RETURNS void LANGUAGE sql AS $$
  INSERT INTO checks(name,ok) VALUES ($1,coalesce($2,false));
$$;

-- Execute the installed pruning logic against a private test table rather
-- than inserting fictitious jobs into a managed extension's history.
CREATE TEMP TABLE history(jobid bigint,status text,end_time timestamptz);
INSERT INTO history SELECT 1,'succeeded',now()-n*interval '1 hour'
FROM generate_series(1,12) AS n;
INSERT INTO history VALUES
  (1,'succeeded',now()-interval '72 hours'),
  (1,'succeeded',now()-interval '72 hours 1 second'),
  (1,'failed',now()-interval '5 days'),
  (1,'running',NULL),
  (2,'succeeded',now()-interval '6 days');
DO $$
DECLARE src text;
BEGIN
  SELECT replace(prosrc, 'cron.job_run_details', 'pg_temp.history') INTO STRICT src
    FROM pg_proc WHERE oid='private.prune_cron_successes()'::regprocedure;
  EXECUTE format('CREATE FUNCTION pg_temp.prune() RETURNS bigint LANGUAGE plpgsql AS %L',src);
END $$;
SELECT pg_temp.check_it('Only older successful runs of frequent jobs pruned', pg_temp.prune()=1);
SELECT pg_temp.check_it('Three-day boundary retained', EXISTS(SELECT FROM history WHERE end_time=now()-interval '72 hours'));
SELECT pg_temp.check_it('Running, failed and infrequent jobs retained',
  (SELECT count(*)=3 FROM history WHERE jobid=2 OR status<>'succeeded'));
SELECT pg_temp.check_it('Cleanup is idempotent',pg_temp.prune()=0);
SELECT pg_temp.check_it('Existing daily cleanup calls the pruner',
  pg_get_functiondef('private.cleanup_operational_history()'::regprocedure) LIKE '%private.prune_cron_successes()%');
SELECT pg_temp.check_it('No new member maintenance rights',
  NOT has_function_privilege('authenticated','private.prune_cron_successes()','EXECUTE')
  AND NOT has_function_privilege('anon','private.queue_staff_alert_email(text,text)','EXECUTE')
  AND NOT has_function_privilege('authenticated','private.queue_staff_alert_email(text,text)','EXECUTE'));

-- Stub the wake-up even for the normal (non-sandbox) delivery path.
CREATE TEMP TABLE wakeups(fn text);
CREATE OR REPLACE FUNCTION private.invoke_edge_worker(p_function text, p_alert_key text)
RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO pg_temp.wakeups VALUES (p_function);
  RETURN true;
END;
$$;
-- Isolate old pending rows for this transaction only.
UPDATE private.staff_alert_emails SET claimed_at=now()
 WHERE sent_at IS NULL AND sandboxed_at IS NULL;
ALTER TABLE private.staff_alert_emails ALTER COLUMN sandboxed_at SET DEFAULT now();
SELECT private.notify_staff('system_health_alert','Capacity sandbox fixture',NULL,'fixture_mail');
SELECT private.set_operational_alert('fixture_hold','Capacity system fixture',1,true);
SELECT private.set_operational_alert('fixture_hold','Capacity system fixture',2,true);
UPDATE private.staff_alert_emails SET created_at=now()-interval '8 hours'
 WHERE alert_key IN ('fixture_mail','fixture_hold');
SELECT private.retry_staff_alert_emails();
SELECT pg_temp.check_it('Staging inbox remains readable and alerts deduplicate',
  (SELECT count(*)=2 FROM public.admin_notifications WHERE message IN ('Capacity sandbox fixture','Capacity system fixture')));
SELECT pg_temp.check_it('No provider invocation from enqueue or retries', NOT EXISTS(SELECT FROM wakeups));
SELECT pg_temp.check_it('Held alerts are not claimable', NOT EXISTS(SELECT FROM public.claim_staff_alert_emails(10)));
SELECT public.complete_staff_alert_email(id,true,NULL) FROM private.staff_alert_emails WHERE alert_key='fixture_mail';
SELECT pg_temp.check_it('Held copies are not marked sent even on a stale callback',
  (SELECT count(*)=2 AND bool_and(sandboxed_at IS NOT NULL AND sent_at IS NULL AND attempts=0)
   FROM private.staff_alert_emails WHERE alert_key IN ('fixture_mail','fixture_hold')));
ALTER TABLE private.staff_alert_emails ALTER COLUMN sandboxed_at DROP DEFAULT;
SELECT private.notify_staff('system_health_alert','Capacity normal fixture',NULL,'fixture_send');
SELECT pg_temp.check_it('Normal mode still wakes provider once',
  (SELECT count(*)=1 FROM wakeups WHERE fn='staff-alert-email'));
SELECT pg_temp.check_it('Normal mode claims only a new item and never replays held mail',
  (SELECT count(*)=1 AND bool_and(alert_key='fixture_send') FROM public.claim_staff_alert_emails(10)));
SELECT public.complete_staff_alert_email(id,false,'fixture retry') FROM private.staff_alert_emails WHERE alert_key='fixture_send';
UPDATE private.staff_alert_emails SET created_at=now()-interval '15 minutes' WHERE alert_key='fixture_send';
SELECT private.retry_staff_alert_emails();
SELECT pg_temp.check_it('Provider retry still works and excludes held copies',
  (SELECT count(*)=2 FROM wakeups WHERE fn='staff-alert-email'));
SELECT pg_temp.check_it('Normal mode claims retry once', (SELECT count(*)=1 FROM public.claim_staff_alert_emails(10)));
SELECT public.complete_staff_alert_email(id,true,NULL) FROM private.staff_alert_emails WHERE alert_key='fixture_send';
SELECT pg_temp.check_it('Successful delivery recorded only for normal items',
  (SELECT sent_at IS NOT NULL AND attempts=2 FROM private.staff_alert_emails WHERE alert_key='fixture_send'));
SELECT pg_temp.check_it('Missing preference rows keep neutral score',
  public.directional_preference_score(gen_random_uuid(),gen_random_uuid())=50);
SELECT pg_temp.check_it('Independent key for every municipal polygon',
  EXISTS(SELECT FROM pg_index WHERE indrelid='private.india_municipal_areas'::regclass AND indisprimary AND indisvalid));
SELECT pg_temp.check_it('All nine lookup indexes are ready', (SELECT count(*)=9 AND bool_and(indisvalid AND indisready)
  FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid
  WHERE c.relname IN ('profiles_city_id_fk_idx','users_onboarding_city_id_fk_idx',
   'profiles_photo_submission_fk_idx','photo_submissions_user_fk_idx','photo_submissions_photo_fk_idx',
   'call_jobs_plan_fk_idx','call_plans_match_fk_idx','message_reports_match_fk_idx','call_pair_prefs_other_fk_idx')));
SELECT '1..' || count(*) FROM checks;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM checks ORDER BY n;
SELECT n,ok,name FROM checks ORDER BY n;
ROLLBACK;
