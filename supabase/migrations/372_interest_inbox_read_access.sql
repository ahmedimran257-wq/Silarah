-- The app loads sent and received interests directly. Fresh databases can
-- lack the default SELECT grant that the two hosted databases already have.
-- Leave existing grants alone and keep writes behind the authenticated RPCs.
DO $inbox$
BEGIN
  IF NOT EXISTS (
    SELECT FROM pg_class c JOIN pg_policy p ON p.polrelid = c.oid
    WHERE c.oid = 'public.interests'::regclass AND c.relrowsecurity
      AND p.polname = 'interests_select' AND p.polcmd = 'r'
  ) THEN
    RAISE EXCEPTION 'Participant read policy missing on interests';
  END IF;
  IF NOT has_table_privilege('authenticated', 'public.interests', 'SELECT') THEN
    GRANT SELECT (id, sender_id, receiver_id, note, status, created_at, expires_at)
      ON public.interests TO authenticated;
  END IF;
END
$inbox$;
