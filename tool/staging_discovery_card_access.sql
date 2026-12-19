-- Staging only. Kept separate from production migrations.
DO $guard$ BEGIN
  IF NOT EXISTS(SELECT FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
    AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'Requires staging'; END IF;
END $guard$;

CREATE OR REPLACE FUNCTION public.record_profile_view(p_viewed_user_id uuid, p_notify_owner boolean DEFAULT false)
 RETURNS TABLE(allowed boolean, views_today integer, daily_limit integer, remaining integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_me uuid := auth.uid();
  v_viewer_profile_id uuid;
  v_viewed_profile_id uuid;
  v_limit integer;
  v_count integer;
  v_inserted boolean := false;
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = 'P0001';
  END IF;

  -- 312: banned/deleted callers are refused (account_restricted).
  PERFORM private.assert_active_member(v_me, false);

  IF p_viewed_user_id IS NULL OR p_viewed_user_id = v_me THEN
    v_limit := public.profile_view_daily_limit(v_me);
    SELECT count(*)::integer INTO v_count
    FROM public.profile_view_daily_seen seen
    WHERE seen.viewer_user_id = v_me
      AND seen.viewed_on = private.member_today(v_me);
    RETURN QUERY SELECT true, v_count, v_limit,
      greatest(v_limit - v_count, 0);
    RETURN;
  END IF;

  IF NOT private.can_access_incognito_profile(v_me, p_viewed_user_id) THEN
    RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0001';
  END IF;

  SELECT p.id INTO v_viewer_profile_id
  FROM public.profiles p
  WHERE p.user_id = v_me
  LIMIT 1;

  SELECT p.id INTO v_viewed_profile_id
  FROM public.profiles p
  WHERE p.user_id = p_viewed_user_id
  LIMIT 1;

  IF v_viewer_profile_id IS NULL OR v_viewed_profile_id IS NULL THEN
    RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.blocks b
    WHERE (b.blocker_id = v_me AND b.blocked_id = p_viewed_user_id)
       OR (b.blocker_id = p_viewed_user_id AND b.blocked_id = v_me)
  ) THEN
    RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0001';
  END IF;

  -- Revalidate a cached card when opened or saved. A person may have paused,
  -- removed their main photo or reported a match after the feed was fetched.
  -- Notification-only calls from existing conversations retain their own access rules.
  IF NOT coalesce(p_notify_owner,false) AND (
    NOT EXISTS (SELECT FROM public.live_discovery_pool target
                JOIN public.live_discovery_pool viewer ON viewer.user_id=v_me
                WHERE target.user_id=p_viewed_user_id
                  AND lower(target.gender::text)<>lower(viewer.gender::text))
    OR EXISTS (SELECT FROM public.reports r WHERE r.reporter_id=v_me AND r.reported_user_id=p_viewed_user_id)
    OR EXISTS (SELECT FROM public.matches link WHERE link.status IN ('blocked','reported')
      AND (link.user_a,link.user_b) IN ((v_me,p_viewed_user_id),(p_viewed_user_id,v_me)))
  ) THEN
    RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0001';
  END IF;

  v_limit := public.profile_view_daily_limit(v_me);

  PERFORM private.enforce_member_feature_rate_limit('discovery_open',v_me,120,60);
  INSERT INTO private.discovery_progress AS g(viewer,profile)
    VALUES(v_me,v_viewed_profile_id)
    ON CONFLICT(viewer,profile) DO UPDATE SET seen_at=excluded.seen_at,
      last_resurfaced_at=CASE WHEN EXISTS(SELECT FROM private.discovery_changes ch
        WHERE ch.profile=g.profile AND ch.changed_at>g.seen_at) THEN excluded.seen_at ELSE g.last_resurfaced_at END
    WHERE NOT g.dismissed AND (g.seen_at < now()-interval '24 hours'
      OR EXISTS (SELECT FROM private.discovery_changes c WHERE c.profile=g.profile AND c.changed_at>g.seen_at));
  INSERT INTO public.profile_view_daily_seen(
    viewer_user_id, viewed_profile_id, viewed_on
  )
  VALUES (v_me, v_viewed_profile_id, private.member_today(v_me))
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_count = ROW_COUNT;
  v_inserted := v_count > 0;

  IF v_inserted THEN
    INSERT INTO public.profile_views(viewer_profile_id, viewed_profile_id)
    VALUES (v_viewer_profile_id, v_viewed_profile_id);
  END IF;

  IF coalesce(p_notify_owner, false) THEN
    BEGIN
      PERFORM private.maybe_queue_profile_view_notification(
        v_me,
        p_viewed_user_id
      );
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Profile view committed without notification enqueue: %',
        SQLERRM;
    END;
  END IF;

  SELECT count(*)::integer INTO v_count
  FROM public.profile_view_daily_seen seen
  WHERE seen.viewer_user_id = v_me
    AND seen.viewed_on = private.member_today(v_me);

  RETURN QUERY SELECT true, v_count, v_limit,
    greatest(v_limit - v_count, 0);
END;
$function$
;
