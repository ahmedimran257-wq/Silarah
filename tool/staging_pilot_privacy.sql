-- Apply to the India staging pilot only. Run the combined rollback checks first.
BEGIN;
DO $guard$ BEGIN
  IF NOT EXISTS(SELECT FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
    AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'Requires staging'; END IF;
END $guard$;

-- The member archive never contains the other participant's private draft,
-- an old message body retained for moderation, or either side of a Discovery pairing.
CREATE OR REPLACE FUNCTION private.member_pilot_archive()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $archive$
DECLARE me uuid:=auth.uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  RETURN jsonb_build_object(
    'saved_search_alerts',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'filters',filters,'last_checked',checked_at,'new_results_at',available_at)
      ORDER BY checked_at,filters) FROM private.pilot_alerts WHERE account=me),'[]'::jsonb),
    'before_nikah_answers',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'match_id',pair,'topic',topic,'answer',choice,'shared',shared) ORDER BY pair,topic)
      FROM private.pilot_answers WHERE member=me),'[]'::jsonb),
    'introduction_messages_sent',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'match_id',i.pair,'turn',line.n,'preset',line.code,'expires',i.until_at)
      ORDER BY i.pair,line.n)
      FROM private.pilot_intros i JOIN public.matches m ON m.id=i.pair
      CROSS JOIN LATERAL unnest(i.lines) WITH ORDINALITY AS line(code,n)
      WHERE me IN(m.user_a,m.user_b) AND (me=i.member)=(line.n%2=1)
      AND i.until_at>now() AND m.status='active'),'[]'::jsonb),
    'sent_message_edits',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'message_id',e.message_id,'edited_at',e.edited_at) ORDER BY e.edited_at)
      FROM private.pilot_edits e JOIN public.messages m ON m.id=e.message_id
      WHERE m.sender_id=me),'[]'::jsonb),
    'discovery_history',coalesce((SELECT jsonb_agg(jsonb_build_object(
      'seen_at',seen_at,'hidden',dismissed,'last_resurfaced_at',last_resurfaced_at)
      ORDER BY seen_at,profile) FROM private.discovery_progress WHERE viewer=me
      AND (dismissed OR seen_at>=now()-interval '60 days')),'[]'::jsonb)
  );
END $archive$;
REVOKE ALL ON FUNCTION private.member_pilot_archive() FROM PUBLIC,anon,authenticated,service_role;

-- Append before computing the existing export row count. Refuse a changed
-- function body or a second installation instead of overwriting new work.
DO $extend$
DECLARE
  original text:=pg_get_functiondef('private.build_personal_data_export(text)'::regprocedure);
  anchor constant text:='  SELECT coalesce(sum(jsonb_array_length(value)), 0)::integer';
BEGIN
  IF cardinality(string_to_array(original,anchor))<>2
    OR position('member_pilot_archive' IN original)>0 THEN
    RAISE EXCEPTION 'Unexpected export function. Review before applying.';
  END IF;
  EXECUTE replace(original,anchor,
    '  v_export := v_export || private.member_pilot_archive();'||chr(10)||anchor);
END $extend$;

-- Remove expired presets, but retain the consumed trial marker. Never reset
-- entitlement or remove the conversation while the introduction is active.
CREATE INDEX pilot_intros_pending_expiry ON private.pilot_intros(until_at)
  WHERE cardinality(lines)>0;
CREATE FUNCTION private.expire_pilot_lines() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $expiry$
DECLARE changed integer;
BEGIN
  WITH expired AS (
    SELECT member FROM private.pilot_intros
    WHERE until_at<=now() AND cardinality(lines)>0
    ORDER BY until_at LIMIT 500 FOR UPDATE SKIP LOCKED
  )
  UPDATE private.pilot_intros i SET lines='{}' FROM expired x WHERE i.member=x.member;
  GET DIAGNOSTICS changed=ROW_COUNT;
  RETURN changed;
END $expiry$;
REVOKE ALL ON FUNCTION private.expire_pilot_lines() FROM PUBLIC,anon,authenticated,service_role;
SELECT cron.schedule('india_pilot_expire_introductions','27 * * * *','SELECT private.expire_pilot_lines()');

-- Only return counts in the normal queue. The earlier text is retrieved
-- separately for one pending report, after another authorization check.
CREATE OR REPLACE FUNCTION public.admin_message_reports_with_holds(p_limit integer DEFAULT 100)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.is_active_admin(ARRAY['super_admin','moderator']) THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE='42501';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(to_jsonb(q) || jsonb_build_object('due_at',mr.due_at,
      'on_hold',h.message_id IS NOT NULL,
      'edit_count',(SELECT count(*) FROM private.pilot_edits e WHERE e.message_id=q.message_id),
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

CREATE FUNCTION public.admin_report_edit_history(p_report_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $history$
DECLARE result jsonb;
BEGIN
  IF public.is_active_admin(ARRAY['super_admin','moderator']) IS NOT TRUE THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE='42501';
  END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'replaced_at',e.edited_at,'text',e.old_body) ORDER BY e.edited_at),'[]'::jsonb)
    INTO result FROM public.message_reports r
    JOIN public.messages m ON m.id=r.message_id AND m.match_id=r.match_id AND m.sender_id=r.reported_user_id
    JOIN private.pilot_edits e ON e.message_id=m.id
    WHERE r.id=p_report_id AND r.status='pending';
  INSERT INTO public.admin_audit_log(admin_id,actor_role,action_type,details)
  VALUES (auth.uid(),public.current_admin_role(),'message_reports_queue_read',
    jsonb_build_object('scope','edit_history','report_id',p_report_id,'versions',jsonb_array_length(result)));
  RETURN result;
END $history$;
REVOKE ALL ON FUNCTION public.admin_report_edit_history(uuid) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.admin_report_edit_history(uuid) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
