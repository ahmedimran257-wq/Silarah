-- Keep accepting the actual version displayed by installed clients.
-- Only new notices, reminders and exports use 2.8.1. Historical consent
-- receipts retain their original version and date.
DO $migration$
DECLARE
  fn regprocedure;
  prior text;
  revised text;
BEGIN
  FOREACH fn IN ARRAY ARRAY[
    'public.begin_signup_consent_transaction(text,jsonb)'::regprocedure,
    'public.finalize_signup_consents(uuid)'::regprocedure,
    'public.sync_my_user(text,text)'::regprocedure,
    'public.get_my_policy_reminder_state()'::regprocedure,
    'public.acknowledge_policy_reminder(text)'::regprocedure,
    'public.download_my_data(text)'::regprocedure
  ] LOOP
    prior := pg_get_functiondef(fn);
    IF position($s$'2.8.1'$s$ in prior) > 0 THEN CONTINUE; END IF;
    revised := replace(prior, $s$'2.7.0', '2.8.0')$s$, $s$'2.7.0', '2.8.0', '2.8.1')$s$);
    IF fn::text LIKE '%signup_consent%' OR fn::text LIKE '%sync_my_user%'
       OR fn::text LIKE '%acknowledge_policy_reminder%' THEN
      IF revised = prior THEN RAISE EXCEPTION 'Missing supported-version list in %', fn; END IF;
    END IF;
    revised := regexp_replace(revised, $p$(<>|=) '2\.8\.0'$p$, $r$\1 '2.8.1'$r$, 'g');
    revised := replace(revised, $s$'2.8.0'::text$s$, $s$'2.8.1'::text$s$);
    IF revised = prior THEN RAISE EXCEPTION 'Missing current-version anchor in %', fn; END IF;
    EXECUTE revised;
  END LOOP;
END;
$migration$;
NOTIFY pgrst, 'reload schema';
