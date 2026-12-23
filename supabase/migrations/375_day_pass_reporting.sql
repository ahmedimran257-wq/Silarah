-- Day passes never set users.subscription_status. Report one paid membership
-- per account without turning a pass into a renewal, a grace period or MRR.
CREATE VIEW private.admin_paid_access WITH (security_invoker = true) AS
  SELECT u.id AS user_id, u.subscription_status::text AS status, u.subscription_expires_at AS ends_at
  FROM public.users u
  WHERE u.subscription_status IN ('active','grace')
    AND (u.subscription_expires_at IS NULL OR u.subscription_expires_at > now())
  UNION ALL
  SELECT r.user_id, 'day_pass'::text, max(r.ends_at)
  FROM private.day_pass_receipts r JOIN public.users u ON u.id = r.user_id
  WHERE NOT r.revoked AND r.starts_at <= now() AND r.ends_at > now()
    AND NOT coalesce(u.subscription_status IN ('active','grace')
      AND (u.subscription_expires_at IS NULL OR u.subscription_expires_at > now()), false)
  GROUP BY r.user_id;
REVOKE ALL ON private.admin_paid_access FROM PUBLIC, anon, authenticated, service_role;

-- The webhook writes day-pass payments to the finance ledger only. That
-- ledger also contains the imported recurring payments. Use one source and
-- never count a call pack, sandbox payment or excluded row as paid Premium.
CREATE VIEW private.admin_premium_sales WITH (security_invoker = true) AS
  SELECT t.user_id, t.currency, t.kind, t.amount
  FROM private.finance_transactions t
  WHERE t.product_kind = 'premium' AND NOT t.excluded
    AND coalesce(t.environment, '') <> 'SANDBOX'
    AND t.kind IN ('subscription_new','subscription_renewal','refund');
REVOKE ALL ON private.admin_premium_sales FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.admin_subscription_summary()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT public.is_active_admin() THEN
    RAISE EXCEPTION 'staff_authorization_required' USING ERRCODE = '42501';
  END IF;
  RETURN (
    SELECT jsonb_build_object(
      'active', count(*) FILTER (WHERE a.status = 'active'),
      'grace', count(*) FILTER (WHERE a.status = 'grace'),
      'dayPasses', count(*) FILTER (WHERE a.status = 'day_pass'),
      'revenue', coalesce((
        SELECT jsonb_agg(to_jsonb(totals) ORDER BY totals.gross DESC, totals.currency)
        FROM (SELECT currency, sum(amount) AS gross
              FROM private.admin_premium_sales WHERE kind <> 'refund' GROUP BY currency) totals
      ), '[]'::jsonb),
      'refunds', (SELECT count(*) FROM private.admin_premium_sales WHERE kind = 'refund')
    ) FROM private.admin_paid_access a
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_subscribers(p_limit integer DEFAULT 100)
RETURNS TABLE(user_id uuid, name text, country_code text, subscription_status text,
  subscription_expires_at timestamptz, product_id text, total_paid numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH page AS (
    SELECT a.* FROM private.admin_paid_access a WHERE public.is_active_admin()
    ORDER BY a.ends_at NULLS LAST, a.user_id
    LIMIT least(greatest(coalesce(p_limit,100),1),100)
  )
  SELECT a.user_id, public.mask_admin_name(concat_ws(' ',p.first_name,p.last_name)),
    p.country_code::text, a.status, a.ends_at,
    CASE WHEN a.status = 'day_pass' THEN 'silarah_day_pass:day-pass'
         ELSE (SELECT se.product_id FROM public.subscription_events se
               WHERE se.user_id = a.user_id
                 AND se.event_type IN ('INITIAL_PURCHASE','RENEWAL','PRODUCT_CHANGE')
                 AND private.finance_base_product(se.product_id) IS DISTINCT FROM 'silarah_day_pass'
               ORDER BY se.event_timestamp_ms DESC NULLS LAST, se.id DESC LIMIT 1) END,
    coalesce((SELECT sum(s.amount) FROM private.admin_premium_sales s
              WHERE s.user_id = a.user_id AND s.kind <> 'refund' AND s.currency = 'INR'),0)
  FROM page a LEFT JOIN public.profiles p ON p.user_id = a.user_id
  ORDER BY a.ends_at NULLS LAST, a.user_id;
$$;

-- Keep staff role checks, MFA, PII masking, audit logs and pagination intact.
-- Refuse to update a routine if the expected expression drifted or occurs twice.
DO $patch$
DECLARE
  item record;
  original text;
BEGIN
  FOR item IN SELECT * FROM (VALUES
    ('admin_member_review(uuid,uuid)', $old$'subscriptionStatus', u.subscription_status,$old$,
      $new$'subscriptionStatus', coalesce((SELECT a.status FROM private.admin_paid_access a WHERE a.user_id=u.id),'none'),$new$),
    ('admin_member_account_state(uuid)', $old$'paidStatus', u.subscription_status,$old$,
      $new$'paidStatus', coalesce((SELECT a.status FROM private.admin_paid_access a WHERE a.user_id=u.id),'none'),$new$),
    ('admin_member_account_state(uuid)', $old$'paidUntil', u.subscription_expires_at,$old$,
      $new$'paidUntil', (SELECT a.ends_at FROM private.admin_paid_access a WHERE a.user_id=u.id),$new$),
    ('admin_user_directory_keyset(text,integer,timestamptz,uuid)', 'u.subscription_status, p.id AS pid',
      $new$coalesce((SELECT a.status FROM private.admin_paid_access a WHERE a.user_id=u.id),'none') AS subscription_status, p.id AS pid$new$),
    ('admin_user_directory_page(text,integer,integer)', 'u.subscription_status::text AS subscription_status',
      $new$coalesce((SELECT a.status FROM private.admin_paid_access a WHERE a.user_id=u.id),'none') AS subscription_status$new$),
    ('admin_user_directory(text,integer)', 'u.subscription_status, p.verification_status',
      $new$coalesce((SELECT a.status FROM private.admin_paid_access a WHERE a.user_id=u.id),'none'), p.verification_status$new$),
    ('admin_online_users(integer)', $old$coalesce(u.subscription_status, 'none')::text$old$,
      $new$coalesce((SELECT a.status FROM private.admin_paid_access a WHERE a.user_id=u.id),'none')$new$),
    ('admin_export_rows(text,text)', $old$'subscription_status', u.subscription_status,$old$,
      $new$'subscription_status', coalesce((SELECT a.status FROM private.admin_paid_access a WHERE a.user_id=u.id),'none'),$new$),
    ('admin_dashboard_overview(integer)', $old$snapshot.payload - 'pendingKyc' - 'pendingPhotoChecks'$old$,
      $new$(snapshot.payload - 'pendingKyc' - 'pendingPhotoChecks') || (SELECT jsonb_build_object(
        'activeSubscriptions', count(*) FILTER (WHERE a.status='active'),
        'dayPasses', count(*) FILTER (WHERE a.status='day_pass')) FROM private.admin_paid_access a)$new$),
    ('admin_finance_overview(date,date,boolean)', $old$WHERE u.subscription_status IN ('active', 'grace')$old$,
      $new$WHERE u.subscription_status IN ('active', 'grace')
        AND (u.subscription_expires_at IS NULL OR u.subscription_expires_at > now())$new$),
    ('admin_finance_overview(date,date,boolean)', $old$'mrr_estimate', coalesce(sum(CASE$old$,
      $new$'dayPasses', (SELECT count(*) FROM private.admin_paid_access a WHERE a.status='day_pass'),
        'mrr_estimate', coalesce(sum(CASE$new$),
    ('admin_campaign_recipient_ids(text,integer)', $old$p_audience = 'free' AND u.subscription_status = 'none'$old$,
      $new$p_audience = 'free' AND u.subscription_status = 'none' AND private.day_pass_until(u.id) IS NULL$new$)
  ) AS changes(signature, needle, replacement)
  LOOP
    original := pg_get_functiondef(('public.' || item.signature)::regprocedure);
    IF cardinality(string_to_array(original,item.needle)) <> 2 THEN
      RAISE EXCEPTION 'Unexpected definition of %', item.signature;
    END IF;
    EXECUTE replace(original,item.needle,item.replacement);
  END LOOP;
END;
$patch$;

REVOKE ALL ON FUNCTION public.admin_subscribers(integer),public.admin_subscription_summary() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_subscribers(integer),public.admin_subscription_summary() TO authenticated;
NOTIFY pgrst, 'reload schema';
