-- Keep the common probes independent of 30 days of successful worker runs.
-- The existing (job_name, started_at) index still serves the history screen.
-- Bound the wait for writers on this small, regularly pruned private ledger.
SET LOCAL lock_timeout = '2s';

-- run_guarded_sql and begin_worker_run look for active or stale executions.
CREATE INDEX job_runs_running_by_job
  ON private.job_runs (job_name, started_at)
  WHERE status = 'running';

-- The staff alert checks all jobs, irrespective of name, over the last day.
CREATE INDEX job_runs_failed_by_start
  ON private.job_runs (started_at) INCLUDE (job_name)
  WHERE status = 'failed';

-- Both the safety clock and moderator dashboard use completion time. An
-- older run can finish last, so started_at is not a substitute here.
CREATE INDEX job_runs_safety_last_success
  ON private.job_runs (finished_at DESC)
  WHERE job_name = 'safety_watch_5m' AND status = 'completed';
