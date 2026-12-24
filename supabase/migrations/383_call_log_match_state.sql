-- Keep v1 intact for installed clients. Project only the current status of
-- the original match, never the status of a later rematch with the same peer.
-- The bounded, authorized page from v1 owns visibility, cursors and masking.
CREATE OR REPLACE FUNCTION public.get_my_call_log_v2(
  p_filter text DEFAULT 'all',
  p_query text DEFAULT NULL,
  p_before timestamptz DEFAULT NULL,
  p_before_id uuid DEFAULT NULL,
  p_limit integer DEFAULT 40,
  p_other_user_id uuid DEFAULT NULL
)
RETURNS TABLE (
  request_id uuid, created_at timestamptz, direction text, outcome text,
  talk_seconds integer, minutes_used integer, match_id uuid, other_user_id uuid,
  other_first_name text, other_last_name text, member_unavailable boolean,
  unseen boolean, match_active boolean
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT l.request_id, l.created_at, l.direction,
    CASE WHEN l.outcome = 'no_answer' AND l.direction = 'outgoing'
          AND NOT l.member_unavailable AND r.status = 'missed'
          AND r.reason IN ('timeout', 'no_device') AND r.delivered_at IS NULL
      THEN 'unreachable' ELSE l.outcome END,
    l.talk_seconds, l.minutes_used, l.match_id, l.other_user_id,
    l.other_first_name, l.other_last_name, l.member_unavailable, l.unseen,
    coalesce(m.status = 'active' AND NOT l.member_unavailable
             AND l.other_user_id IS NOT NULL, false)
  FROM public.get_my_call_log(p_filter, p_query, p_before, p_before_id,
                              p_limit, p_other_user_id) l
  LEFT JOIN public.matches m ON m.id = l.match_id
  LEFT JOIN private.call_requests r ON r.id = l.request_id AND r.caller_id = auth.uid()
  ORDER BY l.created_at DESC, l.request_id DESC;
$function$;
REVOKE ALL ON FUNCTION public.get_my_call_log_v2(text, text, timestamptz, uuid, integer, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_call_log_v2(text, text, timestamptz, uuid, integer, uuid)
  TO authenticated;
