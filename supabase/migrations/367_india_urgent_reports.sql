-- India urgent safety intake. This is an internal triage clock, not an
-- automatic finding against a member. Keep both pre- and post-270 installs
-- compatible without activating any expansion-only features.
DROP TRIGGER IF EXISTS set_report_due_at ON public.reports;

ALTER TABLE public.reports
  ADD COLUMN IF NOT EXISTS due_at timestamptz,
  ADD COLUMN urgent_stage smallint NOT NULL DEFAULT 0,
  DROP CONSTRAINT reports_reason_check,
  ADD CONSTRAINT reports_reason_check CHECK (reason IN (
    'fake_profile','inappropriate_photos','harassment','scam','underage',
    'already_married','offensive_bio','other','harassing_calls','intimate_image','impersonation'));
ALTER TABLE public.message_reports
  ADD COLUMN due_at timestamptz,
  ADD COLUMN urgent_stage smallint NOT NULL DEFAULT 0,
  DROP CONSTRAINT message_reports_reason_check,
  ADD CONSTRAINT message_reports_reason_check CHECK (reason IN (
    'harassment','inappropriate','scam','contact_sharing','other','intimate_image','impersonation'));

-- Preserve existing authorization, MFA, rate limits, match closure and audits.
-- Fail deployment if a routine's expected shape changes.
DO $patch$
DECLARE
  src text;
BEGIN
  src := pg_get_functiondef('public.submit_user_report(uuid,text,text)'::regprocedure);
  src := replace(src, $q$'already_married','offensive_bio','other','intimate_image'$q$,
                      $q$'already_married','offensive_bio','other'$q$);
  src := replace(src, $q$'already_married','offensive_bio','other'$q$,
                      $q$'already_married','offensive_bio','other','harassing_calls','intimate_image','impersonation'$q$);
  IF strpos(src, $q$'harassing_calls','intimate_image','impersonation'$q$) = 0 THEN
    RAISE EXCEPTION 'Profile reason list changed';
  END IF;
  EXECUTE src;

  src := pg_get_functiondef('public.report_chat_message(uuid,text,text)'::regprocedure);
  src := replace(src, $q$'contact_sharing', 'other'$q$,
                      $q$'contact_sharing', 'other', 'intimate_image', 'impersonation'$q$);
  IF strpos(src, $q$'intimate_image', 'impersonation'$q$) = 0 THEN
    RAISE EXCEPTION 'Chat reason list changed';
  END IF;
  EXECUTE src;

  src := pg_get_functiondef('public.admin_reports_by_reason(text,integer)'::regprocedure);
  src := replace(src, $q$'report_id', q.id,$q$, $q$'report_id', q.id, 'due_at', q.due_at,$q$);
  src := replace(src, 'ORDER BY q.created_at ASC', 'ORDER BY q.due_at ASC NULLS LAST, q.created_at ASC, q.id');
  src := replace(src, 'ORDER BY r.created_at ASC', 'ORDER BY r.due_at ASC NULLS LAST, r.created_at ASC, r.id');
  IF strpos(src, 'q.due_at ASC') = 0 OR strpos(src,'r.due_at ASC') = 0
     OR strpos(src, $q$'due_at', q.due_at$q$) = 0 THEN
    RAISE EXCEPTION 'Reports by reason changed';
  END IF;
  EXECUTE src;

  src := pg_get_functiondef('public.admin_reports_queue(integer)'::regprocedure);
  src := regexp_replace(src, $q$ORDER BY \(r.reason = 'intimate_image'\) DESC,\s+coalesce\(r.due_at, r.created_at\) ASC$q$,
    'ORDER BY r.created_at ASC');
  src := replace(src,'ORDER BY r.created_at ASC LIMIT', 'ORDER BY r.due_at ASC NULLS LAST, r.created_at ASC, r.id LIMIT');
  IF strpos(src, 'r.due_at ASC') = 0 THEN RAISE EXCEPTION 'Profile queue changed'; END IF;
  EXECUTE src;

  src := pg_get_functiondef('public.admin_message_reports_queue(integer)'::regprocedure);
  src := replace(src, 'ORDER BY mr.created_at ASC',
                      'ORDER BY mr.due_at ASC NULLS LAST, mr.created_at ASC, mr.id');
  IF strpos(src,'mr.due_at ASC') = 0 THEN RAISE EXCEPTION 'Chat queue changed'; END IF;
  EXECUTE src;
END;
$patch$;

-- Include older clients' broad photo, age, identity and chat categories.
-- A recipient can escalate a pending report, never extend its clock.
CREATE OR REPLACE FUNCTION private.urgent_report_priority(p_reason text)
RETURNS integer LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_reason IN ('intimate_image','impersonation','underage') THEN 2
              WHEN p_reason IN ('fake_profile','inappropriate_photos','inappropriate') THEN 1
              ELSE 0 END;
$$;
REVOKE ALL ON FUNCTION private.urgent_report_priority(text) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.set_report_due_at()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    NEW.created_at := OLD.created_at;
    IF OLD.due_at IS NOT NULL THEN
      NEW.due_at := OLD.due_at;
      IF OLD.status = 'pending' AND NEW.status = 'pending' THEN
        IF private.urgent_report_priority(NEW.reason) < private.urgent_report_priority(OLD.reason) THEN
          NEW.reason := OLD.reason;
        END IF;
        IF OLD.description IS NOT NULL AND NEW.description IS DISTINCT FROM OLD.description THEN
          NEW.description := left(concat_ws(E'\n',OLD.description,NEW.description),1000);
        END IF;
      END IF;
      RETURN NEW;
    END IF;
  END IF;
  NEW.due_at := NULL;
  IF NEW.status = 'pending' AND private.urgent_report_priority(NEW.reason) > 0 THEN
    NEW.due_at := NEW.created_at + interval '2 hours';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.set_report_due_at() FROM PUBLIC, anon, authenticated, service_role;

-- Retain original receipt times even when upgrading an older open case.
UPDATE public.reports SET due_at = created_at + interval '2 hours'
 WHERE status = 'pending' AND private.urgent_report_priority(reason) > 0;
UPDATE public.message_reports SET due_at = created_at + interval '2 hours'
 WHERE status = 'pending' AND private.urgent_report_priority(reason) > 0;

CREATE INDEX reports_pending_deadline ON public.reports(due_at,created_at,id) WHERE status='pending';
CREATE INDEX message_reports_pending_deadline ON public.message_reports(due_at,created_at,id) WHERE status='pending';

CREATE FUNCTION private.alert_urgent_report()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  k text := CASE WHEN TG_TABLE_NAME='reports' THEN 'urgent_profile_report' ELSE 'urgent_message_report' END;
BEGIN
  IF NEW.status <> 'pending' OR NEW.due_at IS NULL THEN RETURN NULL; END IF;
  IF TG_OP = 'UPDATE' AND OLD.due_at IS NOT NULL AND OLD.status = 'pending'
     AND private.urgent_report_priority(OLD.reason) >= private.urgent_report_priority(NEW.reason) THEN
    RETURN NULL;
  END IF;
  PERFORM private.notify_staff(k, format('Urgent %s report. Review now. Access action due by %s if applicable. Use the earliest receipt.',
    CASE WHEN TG_TABLE_NAME='reports' THEN 'profile' ELSE 'message' END,
    private.ist(NEW.due_at)), NEW.reported_user_id, k);
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION private.alert_urgent_report() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER set_report_due_at BEFORE INSERT OR UPDATE ON public.reports
  FOR EACH ROW EXECUTE FUNCTION private.set_report_due_at();
CREATE TRIGGER set_message_report_due_at BEFORE INSERT OR UPDATE ON public.message_reports
  FOR EACH ROW EXECUTE FUNCTION private.set_report_due_at();
CREATE TRIGGER alert_urgent_report AFTER INSERT OR UPDATE OF reason ON public.reports
  FOR EACH ROW EXECUTE FUNCTION private.alert_urgent_report();
CREATE TRIGGER alert_urgent_message AFTER INSERT OR UPDATE OF reason ON public.message_reports
  FOR EACH ROW EXECUTE FUNCTION private.alert_urgent_report();

-- Reuse the monitored staff sweep. One grouped page per queue/stage per
-- sweep, including missed stages after downtime. Row updates and enqueue
-- commit together. Resolved reports stop paging immediately.
CREATE FUNCTION private.capture_urgent_report_alerts()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  t text;
  k text;
  r record;
BEGIN
  FOREACH t IN ARRAY ARRAY['reports','message_reports'] LOOP
    k := CASE WHEN t = 'reports' THEN 'urgent_profile_report' ELSE 'urgent_message_report' END;
    FOR r IN EXECUTE format($q$
      WITH raised AS (
        UPDATE public.%I SET urgent_stage =
          CASE WHEN due_at <= now() THEN 3 WHEN due_at <= now() + interval '60 minutes' THEN 2 ELSE 1 END
        WHERE status = 'pending' AND due_at <= now() + interval '90 minutes'
          AND (urgent_stage < 1 OR (urgent_stage < 2 AND due_at <= now() + interval '60 minutes')
               OR (urgent_stage < 3 AND due_at <= now()))
        RETURNING urgent_stage, due_at
      )
      SELECT urgent_stage, min(due_at) AS earliest, count(*) AS n FROM raised GROUP BY urgent_stage
    $q$, t)
    LOOP
      PERFORM private.notify_staff(k,format('%s urgent %s report(s) %s. Earliest deadline %s. Check access and act now.',
        r.n, CASE WHEN t = 'reports' THEN 'profile' ELSE 'message' END,
        CASE r.urgent_stage WHEN 3 THEN 'overdue' WHEN 2 THEN 'need protective action' ELSE 'need backup review' END,
        private.ist(r.earliest)), NULL, k);
    END LOOP;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION private.capture_urgent_report_alerts() FROM PUBLIC, anon, authenticated, service_role;

DO $patch$
DECLARE
  src text := pg_get_functiondef('private.capture_staff_deadline_alerts()'::regprocedure);
BEGIN
  src := replace(src, '-- Privacy requests: once at 2 days before due, once when overdue.',
    'PERFORM private.capture_urgent_report_alerts();');
  IF strpos(src, 'PERFORM private.capture_urgent_report_alerts();') = 0 THEN
    RAISE EXCEPTION 'Staff sweep changed';
  END IF;
  EXECUTE src;
END;
$patch$;
-- Preserve the void RPC for installed clients. New clients require an
-- actual pending receipt and should not claim a closed case was reopened.
CREATE FUNCTION public.submit_message_report(p_message_id uuid, p_reason text, p_description text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE receipt uuid;
BEGIN
  PERFORM public.report_chat_message(p_message_id,p_reason,p_description);
  SELECT id INTO receipt FROM public.message_reports
   WHERE message_id=p_message_id AND reporter_id=auth.uid() AND status='pending';
  RETURN receipt;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_message_report(uuid,text,text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.submit_message_report(uuid,text,text) TO authenticated;
NOTIFY pgrst, 'reload schema';
