-- Staging only. Keep the normal staff inbox, retain the actual email payload
-- for the existing 30 days, never send it to staff or label it delivered.
-- Run after 365, using the explicit staging project reference. Do not use
-- production credentials on staging. Member emails are independent.
DO $staging$
DECLARE
  staging_ref constant text := 'ykmgkrveucslglxvcyss';
  configured text := (SELECT rtrim(decrypted_secret, '/') FROM vault.decrypted_secrets
                      WHERE name = 'silarah_supabase_url');
BEGIN
  IF configured IS DISTINCT FROM ('https://' || staging_ref || '.supabase.co')
     OR coalesce(nullif(rtrim(current_setting('app.supabase_url', true), '/'), ''), configured) <> configured THEN
    RAISE EXCEPTION 'This script requires the verified staging project';
  END IF;
  PERFORM set_config('lock_timeout', '3s', true);
  LOCK TABLE private.staff_alert_emails IN ACCESS EXCLUSIVE MODE;
  IF EXISTS (SELECT FROM private.staff_alert_emails WHERE sent_at IS NULL
      AND sandboxed_at IS NULL AND claimed_at IS NOT NULL) THEN
    RAISE EXCEPTION 'Inspect in-flight email deliveries before switching modes';
  END IF;
  ALTER TABLE private.staff_alert_emails ALTER COLUMN sandboxed_at SET DEFAULT now();
  UPDATE private.staff_alert_emails SET sandboxed_at = now()
  WHERE sent_at IS NULL AND sandboxed_at IS NULL AND claimed_at IS NULL;
  -- The existing alert may otherwise remain active until the next check.
  PERFORM private.set_operational_alert('staff_alert_emails_failing',
    'Staging staff alerts are retained in the inbox only.', 0, false);
END $staging$;
