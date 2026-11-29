-- Remove the closed-test Premium job (migration 301), at the owner's request
-- on 29 Nov 2026. New accounts no longer get automatic 7-day test Premium and
-- existing automatic grants are no longer renewed; grants already given run
-- out on their own (all by 6 Dec 2026). Grant history and audit entries stay.
-- Staff can still give test Premium by hand with public.admin_grant_test_premium.

DO $$
BEGIN
  PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = 'closed_test_premium_hourly';
END;
$$;

DROP FUNCTION IF EXISTS private.grant_closed_test_premium();
