-- Optional second channel for the staging trial. Run after staging_safety_mail.sql.
-- No registration is selected by this script. Never auto-enrol a phone.
BEGIN;
DO $guard$
DECLARE
  staging_ref constant text := 'ykmgkrveucslglxvcyss';
  u text := (SELECT rtrim(decrypted_secret,'/') FROM vault.decrypted_secrets
               WHERE name='silarah_supabase_url');
BEGIN
 IF u IS DISTINCT FROM ('https://'||staging_ref||'.supabase.co') OR
    coalesce(nullif(rtrim(current_setting('app.supabase_url',true),'/'),''),u)<>u OR
    NOT EXISTS (SELECT FROM pg_attribute WHERE attrelid='private.staff_alert_emails'::regclass
                  AND attname='sandboxed_at' AND atthasdef)
 THEN RAISE EXCEPTION 'Requires sandboxed staging'; END IF;
END $guard$;

CREATE TABLE private.staging_safety_phone (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 registration uuid NOT NULL REFERENCES public.user_fcm_tokens(id) ON DELETE CASCADE,
 member_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 device_digest bytea NOT NULL, token_digest bytea NOT NULL,
 armed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON private.staging_safety_phone FROM PUBLIC,anon,authenticated,service_role;
ALTER TABLE private.staging_safety_phone ENABLE ROW LEVEL SECURITY;

-- Fail closed if the account, device or token changes. Only an explicit
-- new enrolment may start delivery again. Normal timestamp refreshes are safe.
CREATE FUNCTION private.release_staging_safety_phone() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 DELETE FROM private.staging_safety_phone WHERE registration=OLD.id;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.release_staging_safety_phone() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER unpair_staging_safety_phone AFTER UPDATE OF user_id,device_id,fcm_token,platform
ON public.user_fcm_tokens FOR EACH ROW
WHEN ((NEW.user_id,NEW.device_id,NEW.fcm_token,NEW.platform)
 IS DISTINCT FROM (OLD.user_id,OLD.device_id,OLD.fcm_token,OLD.platform))
EXECUTE FUNCTION private.release_staging_safety_phone();

ALTER TABLE private.staging_safety_pages ADD COLUMN push_attempts int NOT NULL DEFAULT 0,
 ADD COLUMN push_claimed_at timestamptz, ADD COLUMN push_accepted_at timestamptz;

CREATE OR REPLACE FUNCTION private.wake_staging_pager() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF NOT EXISTS(SELECT FROM private.staging_safety_pages p
    WHERE p.queued_at>now()-interval '20 minutes' AND (
      (p.accepted_at IS NULL AND p.attempts<3 AND
      (p.claimed_at IS NULL OR p.claimed_at<now()-interval '3 minutes')) OR
      (p.push_accepted_at IS NULL AND p.push_attempts<3 AND
      (p.push_claimed_at IS NULL OR p.push_claimed_at<now()-interval '3 minutes')
      AND EXISTS(SELECT FROM private.staging_safety_phone d WHERE p.queued_at>=d.armed_at))
    )) THEN RETURN; END IF;
  UPDATE private.staging_safety_window SET last_wake=now() WHERE until_at>now()
    AND (last_wake IS NULL OR last_wake < now()-interval '90 seconds');
  IF FOUND THEN PERFORM private.invoke_edge_worker('staging-safety-pager','staging_safety_pager'); END IF;
END $$;

CREATE FUNCTION public.claim_staging_safety_push() RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE target text; armed timestamptz; ids bigint[];
BEGIN
 IF auth.role() IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_role_required'; END IF;
 SELECT t.fcm_token,d.armed_at INTO target,armed FROM private.staging_safety_phone d
 JOIN public.user_fcm_tokens t ON t.id=d.registration AND t.user_id=d.member_id
 JOIN private.staging_safety_window w ON w.singleton=d.singleton
 WHERE t.platform='android' AND w.until_at>now()
   AND extensions.digest(t.device_id,'sha256')=d.device_digest
   AND extensions.digest(t.fcm_token,'sha256')=d.token_digest;
 IF target IS NULL THEN RETURN NULL; END IF;
 WITH picked AS (
   SELECT p.id FROM private.staging_safety_pages p JOIN private.staff_alert_emails s USING(id)
   WHERE p.push_accepted_at IS NULL AND p.push_attempts<3 AND s.sandboxed_at IS NOT NULL
     AND p.queued_at>=armed AND p.queued_at>now()-interval '20 minutes'
     AND (p.push_claimed_at IS NULL OR p.push_claimed_at<now()-interval '3 minutes')
   ORDER BY p.id LIMIT 100 FOR UPDATE OF p SKIP LOCKED
 ), claims AS (
   UPDATE private.staging_safety_pages p SET push_claimed_at=now(),push_attempts=push_attempts+1
     FROM picked WHERE p.id=picked.id RETURNING p.id
 ) SELECT array_agg(id ORDER BY id) INTO ids FROM claims;
 IF ids IS NULL THEN RETURN NULL; END IF;
 RETURN jsonb_build_object('token',target,'ids',ids);
END $$;

CREATE FUNCTION public.complete_staging_safety_push(p_ids bigint[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF auth.role() IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_role_required'; END IF;
 UPDATE private.staging_safety_pages SET push_accepted_at=now() WHERE id=ANY(p_ids)
 AND push_claimed_at IS NOT NULL AND push_accepted_at IS NULL;
END $$;
REVOKE ALL ON FUNCTION public.claim_staging_safety_push(),public.complete_staging_safety_push(bigint[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.claim_staging_safety_push(),public.complete_staging_safety_push(bigint[]) TO service_role;
NOTIFY pgrst,'reload schema';
COMMIT;
