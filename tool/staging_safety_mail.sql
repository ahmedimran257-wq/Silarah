-- Separate, time-limited staging channel. Never release or replay held staff messages.
-- Run only against the explicit staging project, after 371. Disabled on install.
BEGIN;
DO $guard$
DECLARE
  staging_ref constant text := 'ykmgkrveucslglxvcyss';
  u text := (SELECT rtrim(decrypted_secret,'/') FROM vault.decrypted_secrets
                  WHERE name='silarah_supabase_url');
BEGIN
  IF u IS DISTINCT FROM ('https://'||staging_ref||'.supabase.co') OR
     coalesce(nullif(rtrim(current_setting('app.supabase_url',true),'/'),''),u)<>u OR
     NOT EXISTS(SELECT FROM pg_attribute WHERE attrelid='private.staff_alert_emails'::regclass
       AND attname='sandboxed_at' AND atthasdef) THEN RAISE EXCEPTION 'Requires sandboxed staging'; END IF;
END $guard$;

CREATE TABLE private.staging_safety_window (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
  until_at timestamptz,
  last_wake timestamptz
);
INSERT INTO private.staging_safety_window(singleton) VALUES (true);
CREATE TABLE private.staging_safety_pages (
  id bigint PRIMARY KEY REFERENCES private.staff_alert_emails(id) ON DELETE CASCADE,
  queued_at timestamptz NOT NULL DEFAULT now(), claimed_at timestamptz,
  attempts int NOT NULL DEFAULT 0, accepted_at timestamptz
);
REVOKE ALL ON private.staging_safety_pages, private.staging_safety_window FROM PUBLIC,anon,authenticated,service_role;
ALTER TABLE private.staging_safety_pages ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.staging_safety_window ENABLE ROW LEVEL SECURITY;
CREATE FUNCTION private.wake_staging_pager() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF NOT EXISTS(SELECT FROM private.staging_safety_pages WHERE accepted_at IS NULL
    AND attempts<3 AND queued_at>now()-interval '20 minutes'
    AND (claimed_at IS NULL OR claimed_at<now()-interval '3 minutes')) THEN RETURN; END IF;
  UPDATE private.staging_safety_window SET last_wake=now() WHERE until_at>now()
    AND (last_wake IS NULL OR last_wake < now()-interval '90 seconds');
  IF FOUND THEN PERFORM private.invoke_edge_worker('staging-safety-pager','staging_safety_pager'); END IF;
END $$;

CREATE FUNCTION private.route_staging_safety_page() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF NEW.sandboxed_at IS NOT NULL AND NEW.alert_key IN
     ('urgent_profile_report','urgent_message_report','urgent_email_report','safety_clock_stalled')
     AND EXISTS(SELECT FROM private.staging_safety_window WHERE until_at>now()) THEN
    INSERT INTO private.staging_safety_pages(id) VALUES (NEW.id);
    PERFORM private.wake_staging_pager();
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER route_staging_safety_page AFTER INSERT ON private.staff_alert_emails
FOR EACH ROW EXECUTE FUNCTION private.route_staging_safety_page();
REVOKE ALL ON FUNCTION private.wake_staging_pager(),private.route_staging_safety_page()
 FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.claim_staging_safety_page() RETURNS bigint[]
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE result bigint[];
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_role_required'; END IF;
  IF NOT EXISTS(SELECT FROM private.staging_safety_window WHERE until_at>now()) THEN RETURN '{}'; END IF;
  WITH picked AS (
    SELECT p.id FROM private.staging_safety_pages p JOIN private.staff_alert_emails s USING(id)
    WHERE p.accepted_at IS NULL AND p.attempts<3 AND s.sandboxed_at IS NOT NULL
      AND p.queued_at>now()-interval '20 minutes' AND (p.claimed_at IS NULL OR p.claimed_at<now()-interval '3 minutes')
    ORDER BY p.id LIMIT 100 FOR UPDATE OF p SKIP LOCKED
  ), claimed AS (
    UPDATE private.staging_safety_pages p SET claimed_at=now(),attempts=attempts+1 FROM picked
      WHERE p.id=picked.id RETURNING p.id
  ) SELECT array_agg(id ORDER BY id) INTO result FROM claimed;
  RETURN coalesce(result,'{}');
END $$;
CREATE FUNCTION public.complete_staging_safety_page(p_ids bigint[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_role_required'; END IF;
  UPDATE private.staging_safety_pages SET accepted_at=now() WHERE id=ANY(p_ids) AND claimed_at IS NOT NULL AND accepted_at IS NULL;
END $$;
REVOKE ALL ON FUNCTION public.claim_staging_safety_page(),public.complete_staging_safety_page(bigint[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.claim_staging_safety_page(),public.complete_staging_safety_page(bigint[]) TO service_role;

-- Reuse the staging clock without modifying the shared routine.
CREATE FUNCTION private.retry_staging_pages() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  PERFORM private.wake_staging_pager();
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.retry_staging_pages() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER retry_staging_pages AFTER UPDATE OF status ON private.job_runs
FOR EACH ROW WHEN (NEW.job_name='safety_watch_5m' AND NEW.status='completed')
EXECUTE FUNCTION private.retry_staging_pages();
COMMIT;
