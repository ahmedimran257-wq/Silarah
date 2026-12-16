-- No member text, email addresses or other evidence is copied to this clock.
-- Acknowledgement and resolution are different events. Only the existing
-- decision paths can close a member case.
CREATE TABLE private.safety_watch (
  kind text NOT NULL CHECK(kind IN ('profile','message','email')),
  ref uuid NOT NULL,
  received_at timestamptz NOT NULL,
  acknowledged_at timestamptz,
  last_minute int NOT NULL DEFAULT 0,
  PRIMARY KEY(kind,ref)
);
ALTER TABLE private.safety_watch ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.safety_watch FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.sync_safety_watch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  k text := CASE WHEN TG_TABLE_NAME='reports' THEN 'profile' ELSE 'message' END;
BEGIN
  IF TG_OP='DELETE' THEN
    DELETE FROM private.safety_watch WHERE kind=k AND ref=OLD.id;
  ELSIF NEW.status='pending' AND NEW.due_at IS NOT NULL THEN
    IF TG_OP='UPDATE' AND OLD.status='pending' AND OLD.due_at IS NOT NULL
       AND private.urgent_report_priority(NEW.reason)<=private.urgent_report_priority(OLD.reason)
       AND NEW.due_at>=OLD.due_at THEN RETURN NULL; END IF;
    INSERT INTO private.safety_watch AS w(kind,ref,received_at)
    VALUES(k,NEW.id,NEW.due_at-interval '2 hours')
    ON CONFLICT(kind,ref) DO UPDATE
      SET received_at=least(w.received_at,excluded.received_at), acknowledged_at=NULL;
  ELSIF TG_OP='UPDATE' THEN
    DELETE FROM private.safety_watch WHERE kind=k AND ref=NEW.id;
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.sync_safety_watch() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER sync_profile_safety_watch AFTER INSERT OR UPDATE OF status, reason, due_at OR DELETE ON public.reports
FOR EACH ROW EXECUTE FUNCTION private.sync_safety_watch();
CREATE TRIGGER sync_message_safety_watch AFTER INSERT OR UPDATE OF status, reason, due_at OR DELETE ON public.message_reports
FOR EACH ROW EXECUTE FUNCTION private.sync_safety_watch();

INSERT INTO private.safety_watch(kind,ref,received_at)
  SELECT 'profile',id,due_at-interval '2 hours' FROM public.reports WHERE status='pending' AND due_at IS NOT NULL
  UNION ALL
  SELECT 'message',id,due_at-interval '2 hours' FROM public.message_reports WHERE status='pending' AND due_at IS NOT NULL;

CREATE FUNCTION public.admin_safety_watch()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE last_ok timestamptz;
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin','moderator']) THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE='42501';
  END IF;
  SELECT max(finished_at) INTO last_ok FROM private.job_runs
   WHERE job_name='safety_watch_5m' AND status='completed' AND finished_at>now()-interval '24 hours';
  RETURN jsonb_build_object(
    'last_ok',last_ok,
    'healthy',coalesce(last_ok >= now()-interval '12 minutes',false) AND
        EXISTS (SELECT FROM cron.job WHERE active AND jobname='safety_watch_5m'),
    'held',EXISTS(SELECT FROM pg_catalog.pg_attribute WHERE attrelid='private.staff_alert_emails'::regclass
        AND attname='sandboxed_at' AND atthasdef),
    'failed_mail',(SELECT count(*) FROM private.staff_alert_emails WHERE sandboxed_at IS NULL AND sent_at IS NULL
       AND alert_key IN ('urgent_profile_report','urgent_message_report','urgent_email_report')
       AND (attempts>=5 OR created_at<now()-interval '10 minutes')),
    'open_count',(SELECT count(*) FROM private.safety_watch),
    'cases',COALESCE((SELECT jsonb_agg(to_jsonb(q) ORDER BY q.received_at,q.ref) FROM
      (SELECT kind,ref,received_at,acknowledged_at,received_at+interval '2 hours' AS due_at,last_minute
         FROM private.safety_watch ORDER BY received_at,ref LIMIT 200) q),'[]'::jsonb));
END $$;

-- The operator enters only the original mailbox receipt time. Link with
-- the returned opaque reference in the restricted incident record.
CREATE FUNCTION public.admin_safety_action(p_kind text, p_ref uuid, p_action text, p_received_at timestamptz DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE w private.safety_watch%ROWTYPE;
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin','moderator']) THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE='42501';
  END IF;
  IF p_action='register' AND p_kind='email' THEN
    IF p_ref IS NULL OR p_received_at IS NULL OR NOT isfinite(p_received_at) OR p_received_at>now() THEN
      RAISE EXCEPTION 'invalid_receipt';
    END IF;
    INSERT INTO private.safety_watch(kind,ref,received_at) VALUES ('email',p_ref,p_received_at)
      ON CONFLICT DO NOTHING RETURNING * INTO w;
    IF NOT FOUND THEN RETURN p_ref; END IF;
    PERFORM private.notify_staff('urgent_email_report',
      format('Urgent mailbox report. Review the original email now. Check access by %s where applicable.',
      private.ist(p_received_at+interval '2 hours')),NULL,'urgent_email_report');
  ELSE
    SELECT * INTO w FROM private.safety_watch WHERE kind=p_kind AND ref=p_ref FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'case_no_longer_pending'; END IF;
    IF p_action='acknowledge' THEN
      IF w.acknowledged_at IS NOT NULL THEN RETURN p_ref; END IF;
      UPDATE private.safety_watch SET acknowledged_at=now() WHERE kind=p_kind AND ref=p_ref;
    ELSIF p_kind='email' AND p_action IN ('restricted','no_action_required') AND w.acknowledged_at IS NOT NULL THEN
      DELETE FROM private.safety_watch WHERE kind='email' AND ref=p_ref;
    ELSE
      RAISE EXCEPTION 'invalid_safety_action';
    END IF;
  END IF;
  INSERT INTO public.admin_audit_log(admin_id,actor_role,action_type,details)
  VALUES(auth.uid(),public.current_admin_role(),'safety_'||p_action,
    jsonb_build_object('kind',p_kind,'reference',p_ref,'received_at',w.received_at));
  RETURN p_ref;
END $$;
REVOKE ALL ON FUNCTION public.admin_safety_watch(), public.admin_safety_action(text,uuid,text,timestamptz)
 FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_safety_watch(), public.admin_safety_action(text,uuid,text,timestamptz)
 TO authenticated;

-- Existing 30/60/120 staff escalation stays authoritative for member cases.
-- Match it for mailbox cases. Only the first two nudges depend on acknowledgement.
-- One wake per queue and milestone even if several cases arrive together.
CREATE FUNCTION private.safety_tick() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r record; k text;
BEGIN
  PERFORM private.capture_urgent_report_alerts();
  FOR r IN
    WITH pending AS (
      SELECT kind,ref,acknowledged_at,
        floor(extract(epoch FROM (now()-received_at))/60)::int AS age
      FROM private.safety_watch
      WHERE received_at <= now()-interval '10 minutes' FOR UPDATE SKIP LOCKED
    ), milestone AS (
      SELECT kind,ref,CASE
        WHEN age>=120 THEN (age/30)*30
        WHEN age>=90 THEN 90
        WHEN age>=60 THEN 60
        WHEN age>=30 THEN 30
        WHEN acknowledged_at IS NOT NULL THEN 0
        WHEN age>=20 THEN 20 ELSE 10 END AS mark
      FROM pending
    ), advanced AS (
      UPDATE private.safety_watch w SET last_minute=m.mark FROM milestone m
      WHERE w.kind=m.kind AND w.ref=m.ref AND w.last_minute<m.mark
      RETURNING w.kind,w.last_minute,w.received_at
    )
    SELECT kind,last_minute,count(*) AS n,min(received_at)+interval '2 hours' AS deadline
      FROM advanced WHERE kind='email' OR last_minute NOT IN (30,60,120)
      GROUP BY kind,last_minute
  LOOP
    k:='urgent_'||r.kind||'_report';
    PERFORM private.notify_staff(k,format('%s urgent %s report(s). %s Earliest deadline %s.',
      r.n,r.kind,CASE
        WHEN r.last_minute=10 THEN 'No acknowledgement. Open Moderation now.'
        WHEN r.last_minute=20 THEN 'Still unacknowledged. Contact authorized backup now.'
        WHEN r.last_minute>=120 THEN 'Overdue. Review access immediately.'
        ELSE 'Verify access and record the decision now.' END,
      private.ist(r.deadline)),NULL,k);
  END LOOP;

  -- Hourly retries alone are too slow for urgent messages. Do not wake the
  -- worker for held mail or duplicate an in-flight request.
  IF EXISTS(SELECT FROM private.staff_alert_emails WHERE sandboxed_at IS NULL AND sent_at IS NULL
      AND alert_key IN ('urgent_profile_report','urgent_message_report','urgent_email_report')
      AND attempts<5 AND created_at<=now()-interval '4 minutes'
      AND (claimed_at IS NULL OR claimed_at<now()-interval '5 minutes')) THEN
    PERFORM private.invoke_edge_worker('staff-alert-email','staff_alert_email_worker');
  END IF;
END $$;
REVOKE ALL ON FUNCTION private.safety_tick() FROM PUBLIC,anon,authenticated,service_role;
SELECT cron.schedule('safety_watch_5m','*/5 * * * *',
 $cmd$SELECT private.run_guarded_sql('safety_watch_5m','SELECT private.safety_tick()',60);$cmd$);

-- The existing separate staff sweep checks the short clock, including a
-- disabled or missing cron. A database outage still needs an outside monitor.
CREATE FUNCTION private.check_safety_clock() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE stale boolean;
BEGIN
  stale:= NOT EXISTS (SELECT FROM cron.job WHERE jobname='safety_watch_5m' AND active)
    OR NOT EXISTS (SELECT FROM private.job_runs WHERE job_name='safety_watch_5m'
                   AND status='completed' AND finished_at >= now()-interval '12 minutes');
  PERFORM private.set_operational_alert('safety_clock_stalled',
    'Urgent monitoring missed a check. Open Moderation and System health now.',
    CASE WHEN stale THEN 1 ELSE 0 END,stale);
END $$;
REVOKE ALL ON FUNCTION private.check_safety_clock() FROM PUBLIC,anon,authenticated,service_role;

DO $patch$
DECLARE src text:=pg_get_functiondef('private.capture_staff_deadline_alerts()'::regprocedure);
  anchor text:='PERFORM private.capture_urgent_report_alerts();';
BEGIN
  IF array_length(string_to_array(src,anchor),1)<>2 THEN RAISE EXCEPTION 'unexpected staff sweep'; END IF;
  EXECUTE replace(src,anchor,anchor||' PERFORM private.check_safety_clock();');
END $patch$;
