-- Staff-only reversible access restrictions. Never turn a member report
-- alone into a ban, a deletion, or the automatic publication of a photo.
ALTER TABLE public.photos DROP CONSTRAINT photos_status_check,
  ADD CONSTRAINT photos_status_check CHECK (status IN (
    'pending_upload','pending_review','active','rejected','deletion_pending','safety_hold'));

CREATE FUNCTION public.admin_set_photo_safety_hold(p_photo_id uuid, p_hold boolean, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  ph public.photos%ROWTYPE;
  target uuid;
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin','moderator']) THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE='42501';
  END IF;
  IF p_hold IS NULL OR char_length(trim(coalesce(p_reason,''))) NOT BETWEEN 6 AND 500 THEN
    RAISE EXCEPTION 'review_reason_required';
  END IF;
  SELECT * INTO ph FROM public.photos WHERE id = p_photo_id FOR UPDATE;
  IF NOT FOUND OR ph.status <> (CASE WHEN p_hold THEN 'active' ELSE 'safety_hold' END)
     OR ph.admin_approved IS DISTINCT FROM p_hold OR ph.nsfw_cleared IS NOT TRUE
     OR ph.moderation_status IS DISTINCT FROM 'approved' THEN
    RAISE EXCEPTION 'photo_state_changed';
  END IF;
  SELECT user_id INTO STRICT target FROM public.profiles WHERE id = ph.profile_id;
  IF NOT p_hold AND (EXISTS (
      SELECT 1 FROM public.photos x WHERE x.profile_id=ph.profile_id
        AND x.order_index=ph.order_index AND x.status IN ('active','pending_review'))
    OR EXISTS (SELECT 1 FROM private.storage_deletion_jobs j WHERE j.photo_id = ph.id)) THEN
    RAISE EXCEPTION 'photo_replaced_or_removed';
  END IF;
  UPDATE public.photos SET status = CASE WHEN p_hold THEN 'safety_hold' ELSE 'active' END,
    admin_approved = NOT p_hold WHERE id=ph.id;
  INSERT INTO public.admin_audit_log(admin_id, actor_role, action_type,target_user_id,details)
  VALUES (auth.uid(),public.current_admin_role(),
    CASE WHEN p_hold THEN 'photo_safety_hold' ELSE 'photo_safety_release' END,
    target,jsonb_build_object('photo_id',ph.id,'reason',trim(p_reason)));
END;
$$;
REVOKE ALL ON FUNCTION public.admin_set_photo_safety_hold(uuid,boolean,text) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_set_photo_safety_hold(uuid,boolean,text) TO authenticated;

-- Ordinary removal remains available after review. Do not release first.
DO $patch$
DECLARE src text := pg_get_functiondef('public.admin_remove_member_photo(uuid,text)'::regprocedure);
BEGIN
  src := replace(src,$q$v_photo.status NOT IN ('active', 'pending_review', 'rejected')$q$,
                     $q$v_photo.status NOT IN ('active', 'pending_review', 'rejected', 'safety_hold')$q$);
  IF strpos(src, 'safety_hold') = 0 THEN RAISE EXCEPTION 'Photo removal changed'; END IF;
  EXECUTE src;
END;
$patch$;

-- Preserve originals outside all member, guardian, Realtime and export
-- reads. Never store a second copy after release or beyond its source row.
CREATE TABLE private.message_safety_holds (
  message_id uuid PRIMARY KEY REFERENCES public.messages(id) ON DELETE CASCADE,
  original_content text NOT NULL,
  original_translations jsonb,
  held_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.message_safety_holds ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.message_safety_holds FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.protect_held_message()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF EXISTS (SELECT FROM private.message_safety_holds WHERE message_id=NEW.id) THEN
    NEW.content := '[Removed by Silarah]';
    NEW.translations := '{}'::jsonb;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.protect_held_message() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER protect_held_message BEFORE UPDATE OF content,translations ON public.messages
  FOR EACH ROW EXECUTE FUNCTION private.protect_held_message();

CREATE FUNCTION private.set_message_hold(p_message_id uuid, p_hold boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE saved private.message_safety_holds%ROWTYPE;
BEGIN
  IF p_hold THEN
    INSERT INTO private.message_safety_holds(message_id,original_content,original_translations)
      SELECT id,content,translations FROM public.messages WHERE id=p_message_id FOR UPDATE
      ON CONFLICT (message_id) DO NOTHING;
    IF FOUND THEN
      UPDATE public.messages SET content='[Removed by Silarah]',translations='{}'::jsonb WHERE id=p_message_id;
    END IF;
  ELSE
    DELETE FROM private.message_safety_holds WHERE message_id=p_message_id RETURNING * INTO saved;
    IF FOUND THEN
      UPDATE public.messages SET content=saved.original_content,translations=saved.original_translations
        WHERE id=p_message_id;
    END IF;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION private.set_message_hold(uuid,boolean) FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.admin_hold_reported_message(p_report_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r public.message_reports%ROWTYPE;
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin','moderator']) THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE='42501';
  END IF;
  SELECT * INTO r FROM public.message_reports WHERE id=p_report_id AND status='pending' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'message_report_not_pending'; END IF;
  PERFORM private.set_message_hold(r.message_id,true);
  INSERT INTO public.admin_audit_log(admin_id,actor_role,action_type,target_user_id,details)
  VALUES (auth.uid(),public.current_admin_role(),'message_safety_hold',r.reported_user_id,
          jsonb_build_object('report_id',p_report_id));
END;
$$;
REVOKE ALL ON FUNCTION public.admin_hold_reported_message(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_hold_reported_message(uuid) TO authenticated;

-- Preserve the existing MFA, match restoration, sanctions and audit trail.
-- Only dismissal releases a hold. Actioning an urgent message takes it
-- down even when the moderator did not need a separate interim hold.
CREATE FUNCTION private.resolve_message_safety_hold()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF OLD.status='pending' AND NEW.status='dismissed' THEN
    PERFORM private.set_message_hold(NEW.message_id,false);
  ELSIF OLD.status='pending' AND NEW.status='actioned' AND NEW.due_at IS NOT NULL THEN
    PERFORM private.set_message_hold(NEW.message_id,true);
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION private.resolve_message_safety_hold() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER resolve_message_safety_hold AFTER UPDATE OF status ON public.message_reports
  FOR EACH ROW EXECUTE FUNCTION private.resolve_message_safety_hold();

-- Preserve the old staff RPC for older consoles. Add the held original
-- only after the underlying guarded and audited queue has authorized access.
CREATE FUNCTION public.admin_message_reports_with_holds(p_limit integer DEFAULT 100)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin','moderator']) THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE='42501';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(to_jsonb(q) || jsonb_build_object('due_at',mr.due_at,
      'on_hold',h.message_id IS NOT NULL,
      'message_content',coalesce(h.original_content,q.message_content))
      ORDER BY mr.due_at ASC NULLS LAST, mr.created_at, mr.id)
    FROM public.admin_message_reports_queue(p_limit) q
    JOIN public.message_reports mr ON mr.id=q.report_id
    LEFT JOIN private.message_safety_holds h ON h.message_id=q.message_id
  ),'[]'::jsonb);
END;
$$;
REVOKE ALL ON FUNCTION public.admin_message_reports_with_holds(integer) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_message_reports_with_holds(integer) TO authenticated;
NOTIFY pgrst, 'reload schema';
