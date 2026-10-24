-- Silarah — non-consensual intimate image reports (TAKE IT DOWN Act)
--
-- US platforms that host member images must remove a reported intimate
-- image shared without consent within 48 hours of a valid request. Members
-- can now report under a dedicated reason; each such report carries a
-- 48-hour due time and is ordered first in the moderation queue.

ALTER TABLE public.reports
  DROP CONSTRAINT IF EXISTS reports_reason_check;
ALTER TABLE public.reports
  ADD CONSTRAINT reports_reason_check CHECK (reason = ANY (ARRAY[
    'fake_profile', 'inappropriate_photos', 'harassment', 'scam', 'underage',
    'already_married', 'offensive_bio', 'other', 'intimate_image'
  ]));

ALTER TABLE public.reports
  ADD COLUMN IF NOT EXISTS due_at timestamptz;

COMMENT ON COLUMN public.reports.due_at IS
  'Statutory review deadline. Set to 48 hours after an intimate_image report.';

CREATE OR REPLACE FUNCTION private.set_report_due_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.reason = 'intimate_image' THEN
    NEW.due_at := coalesce(
      CASE WHEN TG_OP = 'UPDATE' AND OLD.reason = 'intimate_image'
        THEN OLD.due_at END,
      now() + interval '48 hours'
    );
  ELSIF TG_OP = 'UPDATE' AND OLD.reason = 'intimate_image' THEN
    NEW.due_at := NULL;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.set_report_due_at()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS set_report_due_at ON public.reports;
CREATE TRIGGER set_report_due_at
BEFORE INSERT OR UPDATE OF reason ON public.reports
FOR EACH ROW
EXECUTE FUNCTION private.set_report_due_at();

CREATE INDEX IF NOT EXISTS reports_intimate_image_due
  ON public.reports(due_at)
  WHERE reason = 'intimate_image' AND status = 'pending';

-- Accept the new reason in the member RPC without touching its other rules.
DO $migration$
DECLARE v_original text; v_updated text;
  v_anchor constant text := E'''already_married'',''offensive_bio'',''other''\n';
BEGIN
  SELECT replace(pg_get_functiondef(
    'public.submit_user_report(uuid,text,text)'::regprocedure
  ), E'\r\n', E'\n') INTO v_original;
  IF position(v_anchor IN v_original) = 0 THEN
    RAISE EXCEPTION 'report_reason_anchor_missing';
  END IF;
  v_updated := replace(v_original, v_anchor,
    E'''already_married'',''offensive_bio'',''other'',''intimate_image''\n');
  EXECUTE v_updated;
END;
$migration$;

-- Put statutory reports first, earliest deadline first.
DO $migration$
DECLARE v_original text; v_updated text;
  v_anchor constant text := E'ORDER BY r.created_at ASC LIMIT';
BEGIN
  SELECT replace(pg_get_functiondef(
    'public.admin_reports_queue(integer)'::regprocedure
  ), E'\r\n', E'\n') INTO v_original;
  IF position(v_anchor IN v_original) = 0 THEN
    RAISE EXCEPTION 'report_queue_anchor_missing';
  END IF;
  v_updated := replace(v_original, v_anchor,
    E'ORDER BY (r.reason = ''intimate_image'') DESC,\n'
    || E'    coalesce(r.due_at, r.created_at) ASC LIMIT');
  EXECUTE v_updated;
END;
$migration$;

NOTIFY pgrst, 'reload schema';
