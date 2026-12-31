-- Use the installed query against temporary data. Never seed managed cron tables.
BEGIN;
SET LOCAL statement_timeout = '25s';
CREATE TEMP TABLE schedules(jobid bigint PRIMARY KEY, jobname text, schedule text, active boolean);
CREATE TEMP TABLE history(runid bigint PRIMARY KEY, jobid bigint, start_time timestamptz,
                          status text, return_message text);
CREATE TEMP TABLE alerts(alert_key text, last_value bigint, last_alerted_at timestamptz, is_active boolean);
CREATE TEMP TABLE checks(n serial, name text, ok boolean NOT NULL);
CREATE FUNCTION pg_temp.check_it(text, boolean) RETURNS void LANGUAGE sql AS $$
  INSERT INTO checks(name,ok) VALUES ($1,coalesce($2,false));
$$;
DO $test$
DECLARE
  staff uuid := gen_random_uuid();
  src text;
  snapshot jsonb;
  jobs jsonb;
BEGIN
  SELECT replace(replace(replace(prosrc, 'cron.job_run_details', 'pg_temp.history'),
    'cron.job', 'pg_temp.schedules'), 'private.operational_alert_state', 'pg_temp.alerts')
  INTO STRICT src FROM pg_proc WHERE oid = 'public.admin_scheduled_jobs()'::regprocedure;
  EXECUTE format('CREATE FUNCTION pg_temp.job_snapshot() RETURNS jsonb
    LANGUAGE plpgsql STABLE SET search_path = %L AS %L', '', src);
  PERFORM pg_temp.check_it('Anonymous role has no access',
    NOT has_function_privilege('anon','public.admin_scheduled_jobs()','EXECUTE'));
  INSERT INTO auth.users(id, aud, role, email, email_confirmed_at, created_at, updated_at,
                         raw_app_meta_data, raw_user_meta_data)
    VALUES (staff, 'authenticated', 'authenticated', staff || '@silarah.test', now(), now(), now(), '{}', '{}');
  INSERT INTO auth.sessions(id, user_id, created_at, updated_at, aal)
    VALUES (staff, staff, now(), now(), 'aal2');
  INSERT INTO public.admin_memberships(user_id, role, status) VALUES (staff, 'support', 'active');
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub',staff,'role','authenticated',
    'aal','aal2','session_id',staff)::text,true);
  PERFORM pg_temp.check_it('Missing history and alerts give empty arrays',
    pg_temp.job_snapshot() = '{"jobs":[],"active_alerts":[]}'::jsonb);
  INSERT INTO schedules VALUES (1,'alpha','daily',true),(2,'beta','hourly',true),
    (3,'gamma','daily',false),(4,'delta','hourly',true);
  INSERT INTO history VALUES
    (1,3,now(),'failed','outside window'),
    (2,2,now()-interval '24 hours' + interval '1 second','failed','included'),
    (3,1,now()-interval '24 hours','failed','expired'),
    (4,2,now(),'failed','later start'),
    (5,2,now()-interval '1 hour','failed',E'first line\nhidden details'),
    (6,1,now(),'succeeded','internal result'),
    (7,4,now(),'failed',repeat('x',250)),
    (30001,99,now(),'failed','removed job');
  INSERT INTO alerts VALUES ('active', 3, now(), true), ('cleared', 4, now(), false);
  snapshot := pg_temp.job_snapshot();
  jobs := snapshot->'jobs';
  PERFORM pg_temp.check_it('Excludes removed jobs, sorts failures then name',
    (SELECT array_agg(j->>'name' ORDER BY pos) FROM jsonb_array_elements(jobs)
      WITH ORDINALITY x(j,pos)) = ARRAY['beta','delta','alpha','gamma']);
  PERFORM pg_temp.check_it('Both the 24-hour and run ID boundaries are strict',
    jobs->0->>'failures_24h' = '3' AND jobs->2->>'failures_24h' = '0'
    AND jobs->3->>'failures_24h' = '0');
  PERFORM pg_temp.check_it('Latest run uses run ID and exposes only the first error line',
    jobs->0->>'last_error' = 'first line' AND jobs->0->>'last_status' = 'failed'
    AND (jobs->0->>'last_run_at')::timestamptz = now()-interval '1 hour');
  PERFORM pg_temp.check_it('Error length capped and successful job output private',
    jobs->1->>'last_error' = repeat('x',200) AND jobs->2->'last_error' = 'null'::jsonb);
  PERFORM pg_temp.check_it('Disabled job retained without a recent run',
    jobs->3 @> '{"name":"gamma","active":false,"last_run_at":null,"last_status":null}'::jsonb);
  PERFORM pg_temp.check_it('Only active alerts returned',
    snapshot->'active_alerts' = jsonb_build_array(jsonb_build_object('key','active','value',3,'since',now())));
END $test$;
SELECT '1..' || count(*) FROM checks;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM checks ORDER BY n;
SELECT n,ok,name FROM checks ORDER BY n;
ROLLBACK;
