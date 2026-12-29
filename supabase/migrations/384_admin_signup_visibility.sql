-- Keep the previous RPC available to older admin deployments. The directory
-- reports lifecycle state, not whether a particular viewer may see a profile.
CREATE OR REPLACE FUNCTION public.admin_user_directory_keyset_v2(p_query text DEFAULT ''::text, p_limit integer DEFAULT 50, p_cursor_joined_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_cursor_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(user_id uuid, profile_id uuid, name text, email text, country_code text, gender text, joined_at timestamp with time zone, last_active_at timestamp with time zone, onboarding_step integer, completeness_score integer, visibility text, is_banned boolean, is_shadowbanned boolean, subscription_status text, verification_status text, has_verification_badge boolean, can_approve_profile boolean, approval_block_reason text, member_state text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_query text := trim(coalesce(p_query, ''));
  v_pattern text;
BEGIN
  IF NOT public.is_active_admin() THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE = '42501';
  END IF;
  IF (p_cursor_joined_at IS NULL) <> (p_cursor_id IS NULL) THEN
    RAISE EXCEPTION 'invalid_cursor' USING ERRCODE = '22023';
  END IF;

  v_pattern := '%' || replace(replace(replace(lower(v_query), '\', '\\'), '%', '\%'), '_', '\_') || '%';

  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type, details)
  VALUES (
    auth.uid(),
    public.current_admin_role(),
    'admin_user_directory_read',
    jsonb_build_object(
      'query_present', v_query <> '',
      'limit', v_limit,
      'cursor_present', p_cursor_id IS NOT NULL
    )
  );

  RETURN QUERY
  WITH page AS (
    SELECT u.id, u.email, u.created_at, u.deletion_status, u.deleted_at, u.is_banned, u.is_shadowbanned,
           coalesce((SELECT a.status FROM private.admin_paid_access a WHERE a.user_id=u.id),'none') AS subscription_status, p.id AS pid, p.first_name, p.last_name,
           p.country_code, p.gender, p.last_active_at, coalesce(u.onboarding_step, p.onboarding_step, 0) AS onboarding_step,
           p.completeness_score, p.visibility, p.verification_status,
           p.has_verification_badge, p.onboarding_completed,
           p.marriage_timeline
    FROM public.users u
    LEFT JOIN public.profiles p ON p.user_id = u.id
    WHERE (p.id IS NOT NULL OR u.account_role IN ('member', 'member_guardian'))
      AND u.deletion_status <> 'purged'
      AND (p_cursor_id IS NULL OR (u.created_at, u.id) < (p_cursor_joined_at, p_cursor_id))
      AND (
        v_query = ''
        OR u.id::text = v_query
        OR p.id::text = v_query
        OR lower(concat_ws(' ', p.first_name, p.last_name)) LIKE v_pattern
        OR lower(coalesce(u.email::text, '')) LIKE v_pattern
      )
    ORDER BY u.created_at DESC, u.id DESC
    LIMIT v_limit
  )
  SELECT
    page.id,
    page.pid,
    CASE WHEN page.pid IS NULL THEN 'No profile yet'
         ELSE public.mask_admin_name(concat_ws(' ', page.first_name, page.last_name))::text END,
    public.mask_admin_email(page.email::text)::text,
    page.country_code::text,
    page.gender::text,
    page.created_at::timestamptz,
    page.last_active_at::timestamptz,
    page.onboarding_step::integer,
    page.completeness_score::integer,
    page.visibility::text,
    coalesce(page.is_banned, false),
    coalesce(page.is_shadowbanned, false),
    CASE
      WHEN coalesce(page.subscription_status::text, 'none') = 'none'
       AND EXISTS (SELECT 1 FROM private.test_premium_grants g
                   WHERE g.user_id = page.id AND g.revoked_at IS NULL
                     AND g.starts_at <= now() AND g.expires_at > now())
      THEN 'test_premium'
      ELSE page.subscription_status::text
    END,
    page.verification_status::text,
    coalesce(page.has_verification_badge, false),
    (
      page.pid IS NOT NULL
      AND page.deletion_status = 'active' AND page.deleted_at IS NULL
      AND NOT coalesce(page.is_banned, false)
      AND NOT coalesce(page.is_shadowbanned, false)
      AND page.visibility::text <> 'paused'
      AND coalesce(page.onboarding_completed, false)
      AND page.visibility::text NOT IN ('suspended', 'deactivated')
      AND photo.has_safe_primary
      AND page.marriage_timeline IS NOT NULL
    ),
    CASE
      WHEN page.deletion_status <> 'active' OR page.deleted_at IS NOT NULL THEN 'Deletion requested.'
      WHEN page.pid IS NULL THEN 'No profile has been created.'
      WHEN coalesce(page.is_shadowbanned, false) THEN 'Restricted by moderation.'
      WHEN coalesce(page.is_banned, false) THEN 'Banned users cannot be made visible.'
      WHEN NOT coalesce(page.onboarding_completed, false) THEN 'Onboarding must be complete.'
      WHEN page.visibility::text IN ('suspended', 'deactivated') THEN 'Restore the account first.'
      WHEN page.visibility::text = 'paused' THEN 'Profile is paused.'
      WHEN NOT photo.has_safe_primary THEN 'A safe primary photo is required.'
      WHEN page.marriage_timeline IS NULL THEN 'Marriage timeline is required.'
      ELSE NULL
    END::text,
    CASE
      WHEN page.deletion_status <> 'active' OR page.deleted_at IS NOT NULL THEN 'pending_deletion'
      WHEN page.is_banned THEN 'banned'
      WHEN page.is_shadowbanned THEN 'shadowbanned'
      WHEN page.visibility::text IN ('suspended', 'deactivated') THEN page.visibility::text
      WHEN page.pid IS NULL THEN 'signup_started'
      WHEN NOT coalesce(page.onboarding_completed, false) THEN 'incomplete'
      WHEN page.visibility::text = 'paused' THEN 'paused'
      WHEN NOT photo.has_safe_primary THEN 'photo_required'
      ELSE page.visibility::text
    END
  FROM page
  CROSS JOIN LATERAL (
    SELECT EXISTS (
      SELECT 1 FROM public.photos ph
      WHERE ph.profile_id = page.pid
        AND ph.order_index = 0
        AND ph.admin_approved = true
        AND ph.nsfw_cleared = true
        AND coalesce(ph.status, 'active') = 'active'
    ) AS has_safe_primary
  ) photo
  ORDER BY page.created_at DESC, page.id DESC;
END;
$function$
;

REVOKE ALL ON FUNCTION public.admin_user_directory_keyset_v2(text,integer,timestamptz,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_user_directory_keyset_v2(text,integer,timestamptz,uuid)
  TO authenticated;

-- Scope the calendar boundary to the India dashboard. Other jobs, timestamps,
-- rolling presence windows and user notification time zones stay unchanged.
ALTER FUNCTION private.refresh_admin_metric_snapshots() SET timezone TO 'Asia/Kolkata';
SELECT private.refresh_admin_metric_snapshots();
