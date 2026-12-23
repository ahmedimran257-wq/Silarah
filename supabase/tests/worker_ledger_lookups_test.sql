BEGIN;
SELECT '1..3';

DO $$
BEGIN
  IF (SELECT count(*) FROM pg_index
      WHERE indrelid = 'private.job_runs'::regclass AND indisvalid AND indisready
        AND indexrelid IN ('private.job_runs_running_by_job'::regclass,
                          'private.job_runs_failed_by_start'::regclass,
                          'private.job_runs_safety_last_success'::regclass)) <> 3 THEN
    RAISE EXCEPTION 'Worker lookup index missing or invalid';
  END IF;
END $$;
SELECT 'ok 1 - all worker lookup indexes are ready';

DO $$
DECLARE
  worker text := 'ledger_fixture_' || gen_random_uuid();
BEGIN
  INSERT INTO private.job_runs(job_name,status,started_at) VALUES
    (worker,'running', now() - interval '31 minutes'),
    (worker,'running', now() - interval '30 minutes'),
    (worker,'failed', now() - interval '24 hours'),
    (worker,'completed', now() - interval '2 hours');
  IF NOT private.run_guarded_sql(worker, 'SELECT 1')
     OR private.run_guarded_sql(worker, 'SELECT 1 / 0') THEN
    RAISE EXCEPTION 'Unexpected worker outcome';
  END IF;
  IF (SELECT count(*) FROM private.job_runs WHERE job_name = worker
      AND status = 'failed' AND started_at > now() - interval '24 hours'
      AND error_code IN ('stale_execution','22012')) <> 2
    OR (SELECT count(*) FROM private.job_runs WHERE job_name = worker
        AND status = 'running' AND started_at = now() - interval '30 minutes') <> 1
    OR (SELECT count(*) FROM private.job_runs WHERE job_name = worker
        AND status = 'failed' AND started_at > now() - interval '24 hours') <> 2 THEN
    RAISE EXCEPTION 'Stale execution or failure cutoff changed';
  END IF;
END $$;
SELECT 'ok 2 - successful, stale, current and failed runs stay distinct';

DO $$
BEGIN
  INSERT INTO private.job_runs(job_name,status,started_at,finished_at) VALUES
    ('safety_watch_5m','completed', now() - interval '30 minutes', now() + interval '1 minute'),
    ('safety_watch_5m','completed', now() - interval '10 minutes', now()),
    ('safety_watch_5m','failed', now(), now() + interval '2 minutes'),
    ('ledger_other','completed', now(), now() + interval '3 minutes');
  IF (SELECT max(finished_at) FROM private.job_runs
      WHERE job_name = 'safety_watch_5m' AND status = 'completed'
        AND finished_at > now() - interval '24 hours') IS DISTINCT FROM now() + interval '1 minute' THEN
    RAISE EXCEPTION 'Safety heartbeat must use the most recent successful finish';
  END IF;
END $$;
SELECT 'ok 3 - safety heartbeat follows successful completion time';
ROLLBACK;
