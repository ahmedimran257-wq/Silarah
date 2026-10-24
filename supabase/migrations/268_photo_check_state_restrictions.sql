-- Silarah — photo trust check unavailable in biometric-law states
--
-- The guided photo check scores eye-open and smile probabilities on device
-- and sends temporary captures for human review. Illinois (BIPA), Texas and
-- Washington regulate face-geometry processing, so the check is unavailable
-- to US members located in those states. The server is authoritative: the
-- status RPC reports the restriction before the app opens the camera, and
-- the submission RPC rejects any attempt that bypasses the app.

CREATE OR REPLACE FUNCTION private.photo_check_restricted_region(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles p
    JOIN public.cities c ON c.id = p.city_id
    JOIN public.regions r ON r.id = c.region_id
    WHERE p.user_id = p_user_id
      AND upper(coalesce(p.country_code, r.country_code)) = 'US'
      AND lower(btrim(r.name)) IN ('illinois', 'texas', 'washington')
  ) OR EXISTS (
    SELECT 1
    FROM public.users u
    WHERE u.id = p_user_id
      AND upper(coalesce(u.country_code, '')) = 'US'
      AND lower(btrim(coalesce(u.onboarding_state_name, '')))
        IN ('illinois', 'texas', 'washington')
  );
$$;

REVOKE ALL ON FUNCTION private.photo_check_restricted_region(uuid)
  FROM PUBLIC, anon, authenticated;

DROP FUNCTION public.get_my_photo_verification_status();
CREATE FUNCTION public.get_my_photo_verification_status()
RETURNS TABLE(
  status text,
  submitted_at timestamptz,
  review_deadline timestamptz,
  reviewed_at timestamptz,
  reason text,
  captures_purged_at timestamptz,
  photo_verified_at timestamptz,
  paused_at timestamptz,
  pause_reason text,
  can_submit boolean,
  region_restricted boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_me uuid := private.assert_authenticated();
  v_restricted boolean := private.photo_check_restricted_region(v_me);
BEGIN
  RETURN QUERY
  SELECT
    coalesce(s.status, 'not_started')::text,
    s.submitted_at,
    s.review_deadline,
    s.reviewed_at,
    s.review_reason::text,
    s.captures_purged_at,
    p.photo_verified_at,
    p.photo_verification_paused_at,
    p.photo_verification_pause_reason::text,
    (coalesce(s.status, '') NOT IN ('uploading', 'pending')
      AND NOT v_restricted)::boolean,
    v_restricted
  FROM public.profiles p
  LEFT JOIN LATERAL (
    SELECT latest.*
    FROM public.photo_verification_submissions latest
    WHERE latest.user_id = v_me
    ORDER BY latest.created_at DESC, latest.id DESC
    LIMIT 1
  ) s ON true
  WHERE p.user_id = v_me;
END;
$$;

REVOKE ALL ON FUNCTION public.get_my_photo_verification_status()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_photo_verification_status()
  TO authenticated;

-- Insert the restriction before the per-member lock in the deployed
-- submission RPC, leaving the rest of its contract byte-for-byte intact.
DO $migration$
DECLARE v_original text; v_updated text;
  v_anchor constant text :=
    E'  PERFORM pg_advisory_xact_lock(hashtextextended(p_user_id::text, 206));\n';
BEGIN
  SELECT replace(pg_get_functiondef(
    'public.start_photo_verification_submission(uuid,text,text,text,text)'::regprocedure
  ), E'\r\n', E'\n') INTO v_original;
  IF position(v_anchor IN v_original) = 0 THEN
    RAISE EXCEPTION 'photo_check_submission_anchor_missing';
  END IF;
  v_updated := replace(v_original, v_anchor,
    E'  IF private.photo_check_restricted_region(p_user_id) THEN\n'
    || E'    RAISE EXCEPTION ''photo_check_region_unavailable''\n'
    || E'      USING ERRCODE = ''P0001'';\n'
    || E'  END IF;\n\n'
    || v_anchor);
  EXECUTE v_updated;
END;
$migration$;

COMMENT ON FUNCTION private.photo_check_restricted_region(uuid) IS
  'True for US members located in Illinois, Texas or Washington, where the photo trust check is unavailable.';

NOTIFY pgrst, 'reload schema';
