-- Staging only. Kept outside migrations so no release can silently enable this pilot.
DO $guard$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
      AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'staging only'; END IF;
END $guard$;

-- Phase 1. History is staff-side evidence only. No direct access by either participant.
ALTER TABLE public.messages ADD COLUMN pilot_edited_at timestamptz;
CREATE TABLE private.pilot_edits (
  message_id uuid REFERENCES public.messages ON DELETE CASCADE,
  edited_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  old_body text NOT NULL,
  PRIMARY KEY(message_id,edited_at)
);
CREATE TABLE private.pilot_alerts (
  account uuid REFERENCES public.users ON DELETE CASCADE,
  filters jsonb NOT NULL CHECK (octet_length(filters::text)<=2304),
  checked_at timestamptz NOT NULL DEFAULT now(),
  available_at timestamptz,
  due_at timestamptz NOT NULL DEFAULT now()+interval '6 hours',
  PRIMARY KEY(account,filters)
);
CREATE INDEX pilot_alerts_due ON private.pilot_alerts(due_at);
-- Phases 2 and 3. Only predefined integer choices cross the match boundary.
CREATE TABLE private.pilot_answers (
  pair uuid REFERENCES public.matches ON DELETE CASCADE,
  member uuid REFERENCES public.users ON DELETE CASCADE,
  topic int CHECK(topic BETWEEN 0 AND 7),
  choice int NOT NULL CHECK(choice BETWEEN 0 AND 2),
  shared boolean NOT NULL DEFAULT false,
  PRIMARY KEY(pair,member,topic)
);
CREATE INDEX pilot_answers_owner ON private.pilot_answers(member);
CREATE TABLE private.pilot_intros (
  member uuid PRIMARY KEY REFERENCES public.users ON DELETE CASCADE,
  pair uuid UNIQUE NOT NULL REFERENCES public.matches ON DELETE CASCADE,
  until_at timestamptz NOT NULL DEFAULT now()+interval '24 hours',
  -- Alternating conversation. No member-generated contact details or chat read grant.
  lines smallint[] NOT NULL DEFAULT '{}',
  CHECK (cardinality(lines)<=6)
);
ALTER TABLE private.pilot_edits ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.pilot_alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.pilot_answers ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.pilot_intros ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.pilot_edits,private.pilot_alerts,private.pilot_answers,private.pilot_intros
  FROM PUBLIC,anon,authenticated;

CREATE FUNCTION private.pilot_pair(p_pair uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE me uuid:=private.assert_authenticated(); peer uuid;
BEGIN
  SELECT CASE WHEN user_a=me THEN user_b ELSE user_a END INTO peer
  FROM public.matches WHERE id=p_pair AND status='active' AND me IN (user_a,user_b)
    AND hidden_by_a_at IS NULL AND hidden_by_b_at IS NULL FOR UPDATE;
  IF peer IS NULL OR NOT coalesce(private.guardian_approvals_complete(p_pair),false)
    OR EXISTS (SELECT FROM public.blocks WHERE (blocker_id,blocked_id) IN ((me,peer),(peer,me)))
    OR (SELECT count(*) FROM public.users u JOIN public.profiles p ON p.user_id=u.id
        WHERE u.id IN (me,peer) AND NOT coalesce(u.is_banned,false) AND u.deleted_at IS NULL
          AND NOT coalesce(u.is_shadowbanned,false) AND coalesce(u.messaging_suspended_until,now())<=now()
          AND p.visibility='visible' AND p.onboarding_completed)<>2
    THEN RAISE EXCEPTION 'unavailable'; END IF;
  RETURN peer;
END $$;
REVOKE ALL ON FUNCTION private.pilot_pair(uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION private.pilot_edit(p_id uuid,p_expected text,p_text text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE me uuid:=private.assert_authenticated(); msg public.messages; pair_id uuid; safety record;
BEGIN
  SELECT match_id INTO pair_id FROM public.messages WHERE id=p_id AND sender_id=me;
  PERFORM private.pilot_pair(pair_id);
  IF NOT EXISTS (SELECT FROM public.can_open_chat(pair_id) WHERE allowed AND reason='allowed')
    THEN RAISE EXCEPTION 'unavailable'; END IF;
  SELECT * INTO msg FROM public.messages WHERE id=p_id AND sender_id=me FOR UPDATE;
  IF NOT FOUND OR msg.sent_by_guardian IS TRUE OR msg.content IS DISTINCT FROM p_expected
     OR msg.created_at<=clock_timestamp()-interval '15 minutes' OR msg.created_at>clock_timestamp()
     OR msg.deleted_by_a IS TRUE OR msg.deleted_by_b IS TRUE
     OR msg.status NOT IN ('sent','delivered','read')
     OR EXISTS(SELECT FROM private.message_safety_holds WHERE message_id=p_id)
     OR EXISTS(SELECT FROM public.message_reports WHERE message_id=p_id)
     OR (SELECT count(*) FROM private.pilot_edits WHERE message_id=p_id)>=5
     THEN RAISE EXCEPTION 'unavailable'; END IF;
  IF coalesce(length(btrim(p_text)),0) NOT BETWEEN 1 AND 2000 THEN RETURN 'invalid'; END IF;
  PERFORM private.enforce_member_feature_rate_limit('chat_send',me,60,60);
  SELECT * INTO safety FROM public.chat_safety_check(p_text);
  IF safety.safety_status IS DISTINCT FROM 'clean' THEN
    IF safety.safety_status='blocked' THEN
      PERFORM public.record_chat_safety_violation(me,safety.safety_reason,p_text);
    END IF;
    RETURN 'blocked';
  END IF;
  IF msg.content=safety.sanitized_content THEN RETURN 'unchanged'; END IF;
  INSERT INTO private.pilot_edits(message_id,old_body) VALUES(p_id,msg.content);
  UPDATE public.messages SET content=safety.sanitized_content,translations='{}'::jsonb,
    pilot_edited_at=clock_timestamp() WHERE id=p_id;
  RETURN 'ok';
END $$;

-- Preserve the existing read, delivery and pagination checks.
CREATE FUNCTION private.pilot_messages(p_match_id uuid,p_limit int DEFAULT 50,
  p_before_created_at timestamptz DEFAULT NULL,p_before_id uuid DEFAULT NULL)
RETURNS SETOF jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  PERFORM private.assert_authenticated();
  RETURN QUERY SELECT to_jsonb(v)||jsonb_build_object('pilot_edited_at',m.pilot_edited_at)
    FROM public.get_chat_messages_v2(p_match_id,p_limit,p_before_created_at,p_before_id) v
    JOIN public.messages m ON m.id=v.id ORDER BY v.created_at,v.id;
END $$;

CREATE FUNCTION private.pilot_alert(p_filters jsonb,p_enable boolean DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE me uuid:=private.assert_authenticated();
BEGIN
  IF p_enable IS NULL AND p_filters IS NULL THEN
    RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('filters',s.filters,'new',s.available_at IS NOT NULL))
       FROM private.pilot_alerts s WHERE account=me),'[]'::jsonb);
  END IF;
  IF p_enable IS FALSE THEN
    DELETE FROM private.pilot_alerts WHERE account=me AND filters=p_filters;
  ELSIF p_enable IS NULL THEN
    UPDATE private.pilot_alerts SET available_at=NULL WHERE account=me AND filters=p_filters;
  ELSIF p_enable THEN
    PERFORM private.assert_active_member(me,true);
    PERFORM 1 FROM public.users WHERE id=me FOR UPDATE;
    IF NOT coalesce((SELECT new_compatible_profiles FROM public.notification_prefs WHERE user_id=me),true)
       THEN RAISE EXCEPTION 'alerts_disabled'; END IF;
    IF jsonb_typeof(p_filters) IS DISTINCT FROM 'object' OR octet_length(p_filters::text)>2304
       OR (SELECT count(*) FROM private.pilot_alerts WHERE account=me)>=3
          AND NOT EXISTS(SELECT FROM private.pilot_alerts WHERE account=me AND filters=p_filters)
       THEN RAISE EXCEPTION 'invalid_or_full'; END IF;
    PERFORM private.assert_discovery_filter_entitlement(me,p_filters);
    PERFORM 1 FROM public.get_discovery_feed(me,NULL,NULL,1,p_filters);
    INSERT INTO private.pilot_alerts(account,filters) VALUES(me,p_filters) ON CONFLICT DO NOTHING;
  END IF;
  RETURN coalesce((SELECT jsonb_build_object('enabled',true,'new',available_at IS NOT NULL)
                   FROM private.pilot_alerts WHERE account=me AND filters=p_filters),
                  '{"enabled":false,"new":false}'::jsonb);
END $$;

-- Each preset has its own watermark. Do not run searches as the caller of a public RPC.
CREATE FUNCTION private.pilot_scan() RETURNS int
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE a record; copy record; queued int:=0; fresh boolean;
BEGIN
  IF NOT pg_catalog.pg_try_advisory_xact_lock(687442719) THEN RETURN 0; END IF;
  FOR a IN SELECT s.* FROM private.pilot_alerts s WHERE due_at<=now()
    ORDER BY due_at LIMIT 30 FOR UPDATE SKIP LOCKED
  LOOP
    BEGIN
      fresh:=false;
      IF EXISTS (SELECT FROM public.users u JOIN public.profiles p ON p.user_id=u.id
          LEFT JOIN public.notification_prefs np ON np.user_id=u.id
          WHERE u.id=a.account AND p.visibility='visible' AND u.deleted_at IS NULL
            AND NOT coalesce(u.is_banned,false) AND coalesce(np.new_compatible_profiles,true)) THEN
        SELECT EXISTS(SELECT FROM public.get_discovery_feed(a.account,NULL,NULL,50,a.filters) f
            JOIN public.profiles p ON p.id=f.profile_id WHERE p.approved_at>a.checked_at)
            INTO fresh;
      END IF;
      IF fresh AND NOT EXISTS(SELECT FROM public.notifications WHERE user_id=a.account
          AND type='new_compatible_profiles' AND created_at>now()-interval '24 hours') THEN
        SELECT c.title,c.body INTO copy FROM private.discovery_notification_copy c
          JOIN public.users u ON u.id=a.account WHERE c.language_code IN ('en',lower(u.preferred_language))
          ORDER BY (c.language_code='en') LIMIT 1;
        PERFORM public.queue_notification(a.account,'new_compatible_profiles',copy.title,copy.body,'silarah://discover');
        queued:=queued+1;
      END IF;
      UPDATE private.pilot_alerts SET checked_at=now(),due_at=now()+interval '6 hours',
        available_at=CASE WHEN fresh THEN now() ELSE available_at END
        WHERE account=a.account AND filters=a.filters;
    EXCEPTION WHEN OTHERS THEN
      UPDATE private.pilot_alerts SET due_at=now()+interval '1 hour' WHERE account=a.account AND filters=a.filters;
      RAISE WARNING 'Saved search deferred (%)',SQLSTATE;
    END;
  END LOOP;
  RETURN queued;
END $$;
REVOKE ALL ON FUNCTION private.pilot_scan() FROM PUBLIC,anon,authenticated;
CREATE FUNCTION private.pilot_match(p_pair uuid,p_action text DEFAULT 'read',p_topic int DEFAULT NULL,
 p_choice int DEFAULT NULL,p_shared boolean DEFAULT false,p_turn int DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE me uuid:=private.assert_authenticated(); peer uuid:=private.pilot_pair(p_pair);
  man uuid; trial private.pilot_intros; eligible boolean; answers jsonb; next_turn int;
BEGIN
  IF p_action<>'read' THEN PERFORM private.enforce_member_feature_rate_limit('chat_send',me,60,60); END IF;
  -- Questions are available to both participants. Only mutual opt-in reveals an answer.
  -- Topic 7 is a separate, explicitly shared readiness signal for this match.
  IF p_action IN ('save','erase') THEN
    IF p_topic IS NULL OR p_topic NOT BETWEEN 0 AND 7 THEN RAISE EXCEPTION 'invalid_topic'; END IF;
    IF p_action='erase' THEN
      DELETE FROM private.pilot_answers WHERE pair=p_pair AND member=me AND topic=p_topic;
    ELSE
      IF p_shared IS NULL OR p_choice IS NULL OR p_choice NOT BETWEEN 0 AND 2 THEN
        RAISE EXCEPTION 'invalid_choice'; END IF;
      IF EXISTS(SELECT FROM private.pilot_answers a JOIN private.pilot_answers b
          ON b.pair=a.pair AND a.topic=b.topic AND b.member=peer AND b.shared
          WHERE a.pair=p_pair AND a.member=me AND a.topic=p_topic AND a.shared
          AND a.choice<>p_choice AND a.topic<>7)
        THEN RAISE EXCEPTION 'withdraw_first'; END IF;
      INSERT INTO private.pilot_answers(pair,member,topic,choice,shared)
        VALUES(p_pair,me,p_topic,p_choice,p_shared)
        ON CONFLICT(pair,member,topic) DO UPDATE SET choice=excluded.choice,shared=excluded.shared;
    END IF;
  END IF;
  SELECT jsonb_agg(jsonb_build_object('mine',a.choice,'shared',coalesce(a.shared,false),
    'other',CASE WHEN b.shared AND (a.shared OR t=7) THEN b.choice END) ORDER BY t)
    INTO answers FROM generate_series(0,7) t
    LEFT JOIN private.pilot_answers a ON a.pair=p_pair AND a.member=me AND a.topic=t
    LEFT JOIN private.pilot_answers b ON b.pair=p_pair AND b.member=peer AND b.topic=t;
  SELECT id INTO man FROM public.users WHERE id IN (me,peer) AND lower(gender::text)='male';
  eligible:=man IS NOT NULL AND EXISTS(SELECT FROM public.users WHERE id IN (me,peer)
      AND lower(gender::text)='female') AND NOT public.has_active_premium(man)
      AND NOT EXISTS(SELECT FROM public.guardian_chat_mirrors WHERE match_id=p_pair)
      AND NOT EXISTS(SELECT FROM public.users WHERE id IN (me,peer) AND profile_owner_type::text='guardian');
  SELECT * INTO trial FROM private.pilot_intros WHERE member=man;
  IF p_action='say' THEN
    IF NOT eligible OR p_choice IS NULL OR p_choice NOT BETWEEN 0 AND 7
       OR p_turn IS NULL OR p_turn NOT BETWEEN 0 AND 5 THEN RAISE EXCEPTION 'unavailable'; END IF;
    IF trial.member IS NULL AND me=man AND p_turn=0 THEN
      INSERT INTO private.pilot_intros(member,pair) VALUES(man,p_pair)
         ON CONFLICT DO NOTHING;
    END IF;
    SELECT * INTO trial FROM private.pilot_intros WHERE member=man FOR UPDATE;
    IF trial.pair IS DISTINCT FROM p_pair OR trial.until_at<=clock_timestamp()
        OR cardinality(trial.lines)<>p_turn OR (me=man)<>(p_turn%2=0)
        OR p_choice=ANY(trial.lines) THEN RAISE EXCEPTION 'unavailable'; END IF;
    UPDATE private.pilot_intros SET lines=array_append(lines,p_choice::smallint)
      WHERE member=man RETURNING * INTO trial;
  ELSIF p_action NOT IN ('read','save','erase') THEN RAISE EXCEPTION 'invalid_action';
  END IF;
  next_turn:=coalesce(cardinality(trial.lines),0);
  RETURN jsonb_build_object('answers',answers,'first',man=me,'intro',
    CASE WHEN eligible AND ((trial.member IS NULL AND me=man)
        OR (trial.pair=p_pair AND trial.until_at>clock_timestamp()))
      THEN jsonb_build_object('lines',coalesce(trial.lines,'{}'::smallint[]),
          'until',trial.until_at,'canSend',next_turn<6 AND ((me=man)=(next_turn%2=0))) END);
END $$;
-- Clear private drafts on closure. Spent allowances remain spent until account removal.
CREATE FUNCTION private.pilot_close() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  DELETE FROM private.pilot_answers WHERE pair=NEW.id;
  UPDATE private.pilot_intros SET lines='{}',until_at=now() WHERE pair=NEW.id;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.pilot_close() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER pilot_close AFTER UPDATE OF status ON public.matches FOR EACH ROW
  WHEN (NEW.status IS DISTINCT FROM 'active') EXECUTE FUNCTION private.pilot_close();

CREATE FUNCTION public.pilot_edit(p_id uuid,p_expected text,p_text text)
RETURNS text LANGUAGE sql SECURITY INVOKER SET search_path='' BEGIN ATOMIC
  SELECT private.pilot_edit(p_id,p_expected,p_text);
END;
CREATE FUNCTION public.pilot_messages(p_match_id uuid,p_limit int DEFAULT 50,
  p_before_created_at timestamptz DEFAULT NULL,p_before_id uuid DEFAULT NULL)
RETURNS SETOF jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' BEGIN ATOMIC
  SELECT * FROM private.pilot_messages(p_match_id,p_limit,p_before_created_at,p_before_id);
END;
CREATE FUNCTION public.pilot_alert(p_filters jsonb,p_enable boolean DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' BEGIN ATOMIC
  SELECT private.pilot_alert(p_filters,p_enable);
END;
CREATE FUNCTION public.pilot_match(p_pair uuid,p_action text DEFAULT 'read',p_topic int DEFAULT NULL,
 p_choice int DEFAULT NULL,p_shared boolean DEFAULT false,p_turn int DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' BEGIN ATOMIC
  SELECT private.pilot_match(p_pair,p_action,p_topic,p_choice,p_shared,p_turn);
END;
DO $rights$
DECLARE f regprocedure;
BEGIN
  FOR f IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace ns ON p.pronamespace=ns.oid
    WHERE ns.nspname IN ('public','private') AND p.proname IN ('pilot_edit','pilot_messages','pilot_alert','pilot_match')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role',f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated',f);
  END LOOP;
END $rights$;
-- Zero work until explicitly opted in. Existing notification queue respects quiet hours.
SELECT cron.schedule('india_pilot_saved_searches','19 * * * *',
  $job$SELECT private.pilot_scan() WHERE EXISTS(SELECT FROM private.pilot_alerts WHERE due_at<=now())$job$);
