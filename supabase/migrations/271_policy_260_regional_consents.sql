-- Silarah — policy 2.6.0 (US and Canada regional terms) and photo-check consent
--
-- Backend-first rollout, following migration 264. Installed 2.4.0 and 2.5.0
-- clients keep working and their evidence keeps its displayed version;
-- 2.6.0 becomes the current notice for reminders and exports. No consent is
-- backfilled and a reminder acknowledgement is never treated as consent.
--
-- The second part records the written biometric consent that US members give
-- before the optional photo check, and makes the server require it.

CREATE OR REPLACE FUNCTION public.begin_signup_consent_transaction(
  p_policy_version text, p_acceptances jsonb
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_version text := trim(coalesce(p_policy_version, ''));
BEGIN
  PERFORM private.enforce_pre_auth_rate_limit('signup_consent', 20, 900);
  IF v_version NOT IN ('2.4.0', '2.5.0', '2.6.0') THEN
    RAISE EXCEPTION 'invalid_consent_transaction' USING ERRCODE = 'P0001';
  END IF;
  -- Exact JSON boolean equality rejects missing keys, JSON null, strings,
  -- extra keys and SQL NULL. <> alone is not safe with SQL three-valued logic.
  IF p_acceptances IS DISTINCT FROM '{"terms_of_service":true,"privacy_policy":true,"community_guidelines":true,"age_verification":true,"special_category_religious":true}'::jsonb THEN
    RAISE EXCEPTION 'required_consent_missing' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO private.signup_consent_transactions(policy_version, acceptances)
  VALUES (v_version, p_acceptances) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.finalize_signup_consents(p_transaction_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_user_id uuid := private.assert_authenticated();
  v_email text; v_verified timestamptz;
  v_tx private.signup_consent_transactions%ROWTYPE;
  v_digest text;
BEGIN
  SELECT lower(trim(email)), email_confirmed_at INTO v_email, v_verified
  FROM auth.users WHERE id = v_user_id;
  IF v_verified IS NULL OR nullif(v_email, '') IS NULL THEN
    RAISE EXCEPTION 'verified_signup_identity_required' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_tx FROM private.signup_consent_transactions
  WHERE id = p_transaction_id FOR UPDATE;
  IF NOT FOUND OR v_tx.policy_version NOT IN ('2.4.0', '2.5.0', '2.6.0')
    OR v_tx.bound_email_hash IS DISTINCT FROM encode(
      extensions.digest(convert_to(v_email, 'UTF8'), 'sha256'), 'hex') THEN
    RAISE EXCEPTION 'signup_consent_transaction_unavailable' USING ERRCODE = 'P0001';
  END IF;
  -- Validate even pre-rollout transactions: the previous intake accepted
  -- incomplete objects when a missing key made its comparison SQL NULL.
  IF v_tx.acceptances IS DISTINCT FROM '{"terms_of_service":true,"privacy_policy":true,"community_guidelines":true,"age_verification":true,"special_category_religious":true}'::jsonb THEN
    RAISE EXCEPTION 'required_consent_missing' USING ERRCODE = 'P0001';
  END IF;
  IF v_tx.consumed_at IS NOT NULL THEN
    IF v_tx.consumed_by = v_user_id THEN RETURN; END IF;
    RAISE EXCEPTION 'signup_consent_transaction_unavailable' USING ERRCODE = 'P0001';
  END IF;
  IF v_tx.expires_at <= now() THEN
    RAISE EXCEPTION 'signup_consent_transaction_unavailable' USING ERRCODE = 'P0001';
  END IF;
  -- This preserves the established version-identifier digest convention;
  -- it is NOT a hash of the notice text or evidence of consent to a new version.
  v_digest := encode(extensions.digest(convert_to(
    'silarah-launch-policy:' || v_tx.policy_version || ':terms|privacy|community|age|religious',
    'UTF8'), 'sha256'), 'hex');
  INSERT INTO public.user_consents(user_id, consent_type, version, granted_at,
    revoked_at, evidence_source, policy_digest)
  SELECT v_user_id, required.consent_type, v_tx.policy_version, v_tx.accepted_at,
    NULL, 'verified_signup_transaction:' || v_tx.id::text, v_digest
  FROM (VALUES ('terms_of_service'), ('privacy_policy'), ('community_guidelines'),
    ('age_verification'), ('special_category_religious')) AS required(consent_type)
  -- Retries must not overwrite original evidence or undo a later withdrawal.
  ON CONFLICT (user_id, consent_type, version) DO NOTHING;

  INSERT INTO private.policy_reminder_acknowledgements AS existing
    (user_id, policy_version, acknowledged_at, updated_at)
  VALUES (v_user_id, v_tx.policy_version, v_tx.accepted_at, now())
  ON CONFLICT (user_id) DO UPDATE SET policy_version = EXCLUDED.policy_version,
    acknowledged_at = EXCLUDED.acknowledged_at, updated_at = EXCLUDED.updated_at
  WHERE (existing.policy_version = EXCLUDED.policy_version
      AND existing.acknowledged_at < EXCLUDED.acknowledged_at)
    OR (existing.policy_version <> '2.6.0' AND EXCLUDED.policy_version = '2.6.0');
  UPDATE private.signup_consent_transactions
  SET consumed_by = v_user_id, consumed_at = now() WHERE id = v_tx.id;
END;
$$;

-- Widen only the consent-version predicate of the live provisioning boundary.
DO $migration$
DECLARE v_original text; v_updated text;
  v_anchor constant text := 'consent.version IN (''2.4.0'', ''2.5.0'')';
BEGIN
  SELECT replace(pg_get_functiondef('public.sync_my_user(text,text)'::regprocedure), E'\r\n', E'\n') INTO v_original;
  IF position(v_anchor IN v_original) = 0 THEN
    RAISE EXCEPTION 'policy_260_provisioning_anchor_missing';
  END IF;
  v_updated := replace(v_original, v_anchor,
    'consent.version IN (''2.4.0'', ''2.5.0'', ''2.6.0'')');
  EXECUTE v_updated;
END;
$migration$;

CREATE OR REPLACE FUNCTION public.get_my_policy_reminder_state()
RETURNS TABLE(policy_version text, acknowledged_at timestamptz,
  next_reminder_at timestamptz, reminder_due boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT '2.6.0'::text, reminder.acknowledged_at,
    reminder.acknowledged_at + interval '3 months',
    (reminder.user_id IS NULL OR reminder.policy_version <> '2.6.0'
      OR reminder.acknowledged_at <= now() - interval '3 months')::boolean
  FROM (SELECT private.assert_authenticated() AS user_id) me
  LEFT JOIN private.policy_reminder_acknowledgements reminder ON reminder.user_id = me.user_id;
$$;

CREATE OR REPLACE FUNCTION public.acknowledge_policy_reminder(p_policy_version text)
RETURNS timestamptz LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_user_id uuid := private.assert_authenticated();
  v_version text := trim(coalesce(p_policy_version, '')); v_now timestamptz := now();
BEGIN
  -- Old clients display bundled 2.4.0/2.5.0 and send that version. Let their
  -- blocking sheet close, but leave 2.6.0 due and never fabricate consent or downgrade a newer
  -- acknowledgement. The old client caches this reminder for its normal interval.
  IF v_version NOT IN ('2.4.0', '2.5.0', '2.6.0') THEN
    RAISE EXCEPTION 'policy_version_mismatch' USING ERRCODE = '22023';
  END IF;
  INSERT INTO private.policy_reminder_acknowledgements AS existing
    (user_id, policy_version, acknowledged_at, updated_at)
  VALUES (v_user_id, v_version, v_now, v_now)
  ON CONFLICT (user_id) DO UPDATE SET policy_version = EXCLUDED.policy_version,
    acknowledged_at = EXCLUDED.acknowledged_at, updated_at = EXCLUDED.updated_at
  WHERE existing.policy_version <> '2.6.0' OR EXCLUDED.policy_version = '2.6.0';
  RETURN v_now;
END;
$$;

CREATE OR REPLACE FUNCTION public.download_my_data(p_client_version text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  -- Current notice metadata is not a claim about the member's consent version.
  -- The nested consent records remain unchanged in the authenticated export.
  RETURN jsonb_set(private.build_personal_data_export(p_client_version),
    '{policy_version}', to_jsonb('2.6.0'::text), true);
END;
$$;

REVOKE ALL ON FUNCTION public.begin_signup_consent_transaction(text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.begin_signup_consent_transaction(text,jsonb) TO anon, authenticated;
REVOKE ALL ON FUNCTION public.finalize_signup_consents(uuid), public.get_my_policy_reminder_state(),
  public.acknowledge_policy_reminder(text), public.download_my_data(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finalize_signup_consents(uuid), public.get_my_policy_reminder_state(),
  public.acknowledge_policy_reminder(text), public.download_my_data(text) TO authenticated;
COMMENT ON FUNCTION public.begin_signup_consent_transaction(text,jsonb) IS
  'Rate-limited explicit consent intake: 2.4.0/2.5.0 compatibility and current 2.6.0; actual displayed version is preserved.';

-- ---------------------------------------------------------------------------
-- Written consent for the photo check (US biometric-privacy laws)
-- ---------------------------------------------------------------------------
ALTER TABLE public.user_consents
  DROP CONSTRAINT IF EXISTS user_consents_consent_type_check;
ALTER TABLE public.user_consents
  ADD CONSTRAINT user_consents_consent_type_check CHECK (consent_type = ANY (ARRAY[
    'terms_of_service', 'privacy_policy', 'community_guidelines',
    'age_verification', 'special_category_religious', 'photo_check_biometric'
  ]));

CREATE OR REPLACE FUNCTION private.photo_check_consent_required(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.users u
    LEFT JOIN public.profiles p ON p.user_id = u.id
    WHERE u.id = p_user_id
      AND upper(coalesce(p.country_code, u.country_code, '')) IN ('US', 'USA')
  ) AND NOT EXISTS (
    SELECT 1 FROM public.user_consents c
    WHERE c.user_id = p_user_id
      AND c.consent_type = 'photo_check_biometric'
      AND c.revoked_at IS NULL
  );
$$;

REVOKE ALL ON FUNCTION private.photo_check_consent_required(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.record_photo_check_consent(p_policy_version text)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user_id uuid := private.assert_authenticated();
  v_version text := trim(coalesce(p_policy_version, ''));
  v_now timestamptz := now();
BEGIN
  IF v_version <> '2.6.0' THEN
    RAISE EXCEPTION 'policy_version_mismatch' USING ERRCODE = '22023';
  END IF;
  IF private.photo_check_restricted_region(v_user_id) THEN
    RAISE EXCEPTION 'photo_check_region_unavailable' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.user_consents AS existing(
    user_id, consent_type, version, granted_at, revoked_at,
    evidence_source, policy_digest
  ) VALUES (
    v_user_id, 'photo_check_biometric', v_version, v_now, NULL,
    'in_app_photo_check_notice',
    encode(extensions.digest(convert_to(
      'silarah-photo-check-biometric:' || v_version, 'UTF8'), 'sha256'), 'hex')
  )
  ON CONFLICT (user_id, consent_type, version) DO UPDATE
  SET granted_at = EXCLUDED.granted_at,
      revoked_at = NULL,
      evidence_source = EXCLUDED.evidence_source
  WHERE existing.revoked_at IS NOT NULL;
  RETURN v_now;
END;
$$;

REVOKE ALL ON FUNCTION public.record_photo_check_consent(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_photo_check_consent(text) TO authenticated;

-- Report the consent requirement alongside the state restriction.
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
  region_restricted boolean,
  consent_required boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_me uuid := private.assert_authenticated();
  v_restricted boolean := private.photo_check_restricted_region(v_me);
  v_consent_required boolean := private.photo_check_consent_required(v_me);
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
    v_restricted,
    v_consent_required AND NOT v_restricted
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

-- Reject submissions from US members who have not consented.
DO $migration$
DECLARE v_original text; v_updated text;
  v_anchor constant text :=
    E'  PERFORM pg_advisory_xact_lock(hashtextextended(p_user_id::text, 206));\n';
BEGIN
  SELECT replace(pg_get_functiondef(
    'public.start_photo_verification_submission(uuid,text,text,text,text)'::regprocedure
  ), E'\r\n', E'\n') INTO v_original;
  IF position(v_anchor IN v_original) = 0
    OR position('photo_check_region_unavailable' IN v_original) = 0 THEN
    RAISE EXCEPTION 'photo_check_consent_anchor_missing';
  END IF;
  v_updated := replace(v_original, v_anchor,
    E'  IF private.photo_check_consent_required(p_user_id) THEN\n'
    || E'    RAISE EXCEPTION ''photo_check_consent_required''\n'
    || E'      USING ERRCODE = ''P0001'';\n'
    || E'  END IF;\n\n'
    || v_anchor);
  EXECUTE v_updated;
END;
$migration$;

COMMENT ON FUNCTION public.record_photo_check_consent(text) IS
  'Records the written consent US members give before the optional photo check.';

NOTIFY pgrst, 'reload schema';
