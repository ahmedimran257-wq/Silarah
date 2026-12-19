-- Run only after installing the staging pilot. All changes roll back.
BEGIN;
SET LOCAL statement_timeout = '45s';
SET LOCAL lock_timeout = '5s';
SET LOCAL request.jwt.claims = '{"role":"service_role"}';

DO $guard$
DECLARE
  configured_url text := coalesce(nullif(rtrim(current_setting('app.supabase_url', true), '/'), ''),
    (SELECT rtrim(decrypted_secret, '/') FROM vault.decrypted_secrets
     WHERE name = 'silarah_supabase_url'));
BEGIN
  IF configured_url IS NOT NULL AND split_part(split_part(configured_url, '://', 2), '.', 1) <> 'ykmgkrveucslglxvcyss'
     AND configured_url !~ '^http://(127\.0\.0\.1|localhost|kong)(:|$)' THEN
    RAISE EXCEPTION 'Discovery fixtures require the staging project';
  END IF;
END $guard$;

CREATE TEMP TABLE t_results (
  n integer GENERATED ALWAYS AS IDENTITY, name text, ok boolean NOT NULL
) ON COMMIT DROP;
CREATE FUNCTION pg_temp.ok(rule text, passed boolean) RETURNS void LANGUAGE sql AS $$
  INSERT INTO t_results(name, ok) VALUES (rule, coalesce(passed, false));
$$;

-- Inspect the scheduler without ever running the old database-wide UPDATE.
SELECT pg_temp.ok('No active job pauses inactive members', NOT EXISTS (
  SELECT FROM cron.job WHERE active AND
    (jobname = 'hide_inactive_profiles_daily' OR command ILIKE '%hide_inactive_profiles%')
));

-- Use existing directory entries on staging and seed missing states in CI.
-- A unique sect filter isolates the feed even for free accounts. Give stale profiles the
-- larger UUIDs, so a descending UUID tie-break alone would put them first.
CREATE TEMP TABLE members ON COMMIT DROP AS
WITH run AS (
  SELECT gen_random_uuid()::text AS batch,
         coalesce((SELECT min(c.id) FROM public.cities c JOIN public.regions r ON r.id = c.region_id
           WHERE r.country_code = 'IN' AND r.name = 'Telangana'),
           public.get_or_create_city('QA Home','Telangana','India','IN',17.31,78.42)) AS home,
         coalesce((SELECT min(c.id) FROM public.cities c JOIN public.regions r ON r.id = c.region_id
           WHERE r.country_code = 'IN' AND r.name = 'Karnataka'),
           public.get_or_create_city('QA Away','Karnataka','India','IN',12.29,76.64)) AS away
), cases(n, label, days_away) AS (VALUES
  (1, 'viewer', 0), (2, 'recent_a', 3), (3, 'recent_b', 3),
  (4, 'day31', 31), (5, 'day91', 91), (6, 'private', 120),
  (7, 'day13', 13), (8, 'day15', 15), (9, 'unknown', NULL),
  (10, 'manual', 91), (11, 'no_photo', 0), (12, 'secondary_only', 0),
  (13, 'rejected', 0), (14, 'removing', 0), (15, 'same_gender', 0),
  (16, 'blocked', 0), (17, 'blocked_by', 0), (18, 'reported', 0),
  (19, 'suspended', 0), (20, 'deactivated', 0), (21, 'unfinished', 0),
  (22, 'unapproved', 0), (23, 'banned', 0), (24, 'shadowbanned', 0),
  (25, 'deleted', 0), (26, 'incognito', 0)
)
SELECT cases.*, batch, gen_random_uuid() AS uid,
       (left(batch, 32) || lpad(n::text, 4, '0'))::uuid AS pid,
       'DiscoveryFixture-' || batch AS sect,
       CASE WHEN label IN ('viewer','same_gender') THEN 'male' ELSE 'female' END AS gender,
       CASE WHEN label = 'private' THEN away ELSE home END AS city_id
FROM cases CROSS JOIN run;

-- Mark every synthetic identity before creating an eligible profile. The
-- availability trigger then skips notification fan-out for the entire batch.
INSERT INTO auth.users(id, role, aud) SELECT uid, 'authenticated', 'authenticated' FROM members;
INSERT INTO public.test_fixture_batches(batch_id, fixture_kind, requested_count, target_project_ref)
  SELECT batch, 'discovery_profiles', count(*), 'ykmgkrveucslglxvcyss' FROM members GROUP BY batch;
INSERT INTO public.test_fixture_members(batch_id, user_id, fixture_index, gender)
  SELECT batch, uid, n, gender FROM members;
INSERT INTO public.users(id, gender, country_code, onboarding_completed, subscription_status,
                         subscription_expires_at, is_banned, is_shadowbanned, deleted_at)
  SELECT uid, gender, 'IN', label <> 'unfinished',
         CASE WHEN label IN ('incognito','private') THEN 'active' ELSE 'none' END,
         CASE WHEN label IN ('incognito','private') THEN now() + interval '1 hour' END,
         label = 'banned', label = 'shadowbanned', CASE WHEN label = 'deleted' THEN now() END
  FROM members;
INSERT INTO public.profiles(id, user_id, first_name, last_name, date_of_birth, gender, city_id,
                            country_code, sect, visibility, onboarding_completed, approved_at,
                            last_active_at, photo_privacy)
  SELECT pid, uid, 'Discovery', 'Fixture',
         current_date - make_interval(years => CASE WHEN label = 'private' THEN 40 ELSE 28 END),
         gender, city_id, 'IN', sect,
         CASE WHEN label IN ('suspended','deactivated') THEN label ELSE 'visible' END,
         label <> 'unfinished', CASE WHEN label <> 'unapproved' THEN now() - interval '180 days' END,
         now() - days_away * interval '1 day',
         CASE WHEN label = 'private' THEN 'request_only' ELSE 'public' END
  FROM members;

-- The photo trigger recomputes static rank. Offset its existing recency
-- points through the normal penalty input before it fires. No triggers are
-- disabled. The paired candidates have identical feed inputs except activity.
UPDATE public.user_glicko_ratings g
SET casual_penalty = (private.profile_rank_breakdown(p)->>'recency')::integer
FROM members m JOIN public.profiles p ON p.id = m.pid
WHERE g.user_id = m.uid AND m.label IN ('recent_a','recent_b','day31','day91');

INSERT INTO public.photos(profile_id, storage_path, order_index, status, admin_approved,
                          nsfw_cleared, moderation_status, blurhash)
  SELECT pid, uid || '/main.jpg', 0,
         CASE label WHEN 'rejected' THEN 'rejected' WHEN 'removing' THEN 'deletion_pending'
              ELSE 'active' END,
         label <> 'rejected', label <> 'rejected',
         CASE WHEN label = 'rejected' THEN 'rejected' ELSE 'approved' END, 'fixture'
  FROM members WHERE label NOT IN ('no_photo','secondary_only');
INSERT INTO public.photos(profile_id, storage_path, order_index, status, admin_approved,
                          nsfw_cleared, moderation_status)
  SELECT pid, uid || '/extra.jpg', 1, 'active', true, true, 'approved'
  FROM members WHERE label IN ('secondary_only','rejected');
INSERT INTO public.blocks(blocker_id, blocked_id)
  SELECT CASE WHEN m.label = 'blocked' THEN v.uid ELSE m.uid END,
         CASE WHEN m.label = 'blocked' THEN m.uid ELSE v.uid END
  FROM members v CROSS JOIN members m WHERE v.label = 'viewer' AND m.label IN ('blocked','blocked_by');
INSERT INTO public.reports(reporter_id, reported_user_id, reason)
  SELECT v.uid, m.uid, 'other' FROM members v CROSS JOIN members m
  WHERE v.label = 'viewer' AND m.label = 'reported';
INSERT INTO private.premium_privacy_settings(user_id, incognito_requested, entitlement_active, entitlement_expires_at)
  SELECT uid, true, true, now() + interval '1 hour' FROM members WHERE label = 'incognito';

DO $setup$
BEGIN
  IF NOT (SELECT count(*) = 4 AND count(DISTINCT p.static_rank_score) = 1
          FROM members m JOIN public.profiles p ON p.id = m.pid
          WHERE m.label IN ('recent_a','recent_b','day31','day91')) THEN
    RAISE EXCEPTION 'Cannot isolate live activity ranking without four equal stored scores';
  END IF;
END $setup$;

GRANT SELECT ON members TO authenticated;
GRANT INSERT ON t_results TO authenticated;
CREATE TEMP TABLE pilot_ids AS SELECT gen_random_uuid() AS first_pair,gen_random_uuid() AS next_pair;
INSERT INTO public.matches(id,user_a,user_b,status,guardian_approved)
  SELECT first_pair,v.uid,f.uid,'active',true FROM pilot_ids,members v,members f WHERE v.label='viewer' AND f.label='recent_a'
  UNION ALL SELECT next_pair,v.uid,f.uid,'active',true FROM pilot_ids,members v,members f WHERE v.label='viewer' AND f.label='recent_b';
GRANT SELECT ON pilot_ids TO authenticated;
SET LOCAL ROLE authenticated;
CREATE FUNCTION pg_temp.sign_in(who text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE member_id uuid;
BEGIN
  SELECT uid INTO STRICT member_id FROM members WHERE label = who;
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', member_id, 'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', member_id::text, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
END $$;

CREATE FUNCTION pg_temp.denied(stmt text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE stmt;
  RETURN false;
EXCEPTION WHEN SQLSTATE 'P0001' OR insufficient_privilege THEN RETURN true;
END $$;
DO $checks$
DECLARE a uuid:=(SELECT first_pair FROM pilot_ids); b uuid:=(SELECT next_pair FROM pilot_ids);
  item uuid; v jsonb; i int; filters jsonb:=(SELECT jsonb_build_object('sect',sect) FROM members LIMIT 1);
BEGIN
  PERFORM pg_temp.sign_in('recent_a');
  SELECT message_id INTO item FROM public.send_chat_message(a,'I would like to meet your family.');
  PERFORM pg_temp.ok('Paid gate unchanged for women',item IS NOT NULL);
  PERFORM pg_temp.ok('Edit within window',public.pilot_edit(item,'I would like to meet your family.','When should our families meet?')='ok');
  PERFORM pg_temp.ok('Optimistic edit rejects stale text',pg_temp.denied(format('select public.pilot_edit(%L,%L,%L)',item,'I would like to meet your family.','New')));
  SELECT x INTO v FROM public.pilot_messages(a) x LIMIT 1;
  PERFORM pg_temp.ok('Read has edited marker',v->>'content'='When should our families meet?' AND v->>'pilot_edited_at' IS NOT NULL);
  PERFORM pg_temp.ok('Edit rejects contact details',public.pilot_edit(item,v->>'content','Email me at demo@example.invalid')='blocked');
  PERFORM pg_temp.ok('Edit history inaccessible to members',pg_temp.denied('select * from private.pilot_edits'));
  PERFORM pg_temp.ok('Cannot initiate as recipient',pg_temp.denied(format('select public.pilot_match(%L,''say'',NULL,1,false,0)',a)));
  v:=public.pilot_match(a,'save',0,0,false);
  PERFORM pg_temp.ok('Draft visible to author only',v#>>'{answers,0,mine}'='0' AND v#>>'{answers,0,other}' IS NULL);
  PERFORM pg_temp.sign_in('day91');
  PERFORM pg_temp.ok('Outsider cannot see the pair',pg_temp.denied(format('select public.pilot_match(%L)',a)));
  PERFORM pg_temp.ok('Outsider cannot edit',pg_temp.denied(format('select public.pilot_edit(%L,%L,%L)',item,'When should our families meet?','Hello')));
  PERFORM pg_temp.sign_in('viewer');
  PERFORM pg_temp.ok('Free man blocked from normal chat',pg_temp.denied(format('select public.send_chat_message(%L,''Hello'')',a)));
  PERFORM pg_temp.ok('Free man cannot fetch paid history',pg_temp.denied(format('select public.pilot_messages(%L)',a)));
  v:=public.pilot_match(a,'save',0,2,true);
  PERFORM pg_temp.ok('One consent cannot reveal answers',v#>>'{answers,0,other}' IS NULL);
  PERFORM pg_temp.ok('Reject codes outside preset catalogue',pg_temp.denied(format('select public.pilot_match(%L,''save'',0,999,true)',a)));
  PERFORM pg_temp.sign_in('recent_a');
  v:=public.pilot_match(a,'save',0,0,true);
  PERFORM pg_temp.ok('Both opt in, reveal',v#>>'{answers,0,other}'='2');
  PERFORM public.pilot_match(a,'erase',0);
  PERFORM public.pilot_match(a,'save',7,1,true);
  PERFORM pg_temp.sign_in('viewer');
  v:=public.pilot_match(a);
  PERFORM pg_temp.ok('Withdrawal hides answers',v#>>'{answers,0,other}' IS NULL);
  PERFORM pg_temp.ok('Per-match family readiness',v#>>'{answers,7,other}'='1' AND public.pilot_match(b)#>>'{answers,7,other}' IS NULL);
  PERFORM pg_temp.ok('No reply notification from questions or drafts', NOT EXISTS(SELECT FROM public.notifications WHERE type='pilot_reply' AND deep_link='silarah://before-nikah/'||a));
  FOR i IN 0..5 LOOP
    PERFORM pg_temp.sign_in(CASE WHEN i%2=0 THEN 'viewer' ELSE 'recent_a' END);
    v:=public.pilot_match(a,'say',NULL,i,false,i);
    PERFORM pg_temp.ok('Alternating preset turn '||i,jsonb_array_length(v#>'{intro,lines}')=i+1);
    PERFORM pg_temp.ok('Sender does not see own alert '||i,v->>'reply_id' IS NULL);
    PERFORM pg_temp.ok('Replay refused '||i,pg_temp.denied(format('select public.pilot_match(%L,''say'',NULL,6,false,%s)',a,i)));
  END LOOP;
  PERFORM pg_temp.sign_in('viewer');
  PERFORM pg_temp.ok('Final recipient can reconcile a single reply',public.pilot_match(a)->>'reply_id' IS NOT NULL);
  PERFORM pg_temp.ok('Seventh turn blocked',pg_temp.denied(format('select public.pilot_match(%L,''say'',NULL,6,false,6)',a)));
  PERFORM pg_temp.ok('Second match cannot consume a second trial',pg_temp.denied(format('select public.pilot_match(%L,''say'',NULL,0,false,0)',b)));
  PERFORM pg_temp.ok('No call eligibility',
   public.propose_call_plan(a,now()+interval '1 day')->>'outcome'='premium_required');
  PERFORM pg_temp.ok('No general chat grant after trial',pg_temp.denied(format('select public.send_chat_message(%L,''Hello'')',a)));
  PERFORM pg_temp.ok('Saved search starts off',public.pilot_alert(filters)->>'enabled'='false');
  PERFORM pg_temp.ok('Enable first saved search',public.pilot_alert(filters,true)->>'enabled'='true');
  PERFORM public.pilot_alert(filters||'{"age_min":35}',true);
  PERFORM public.pilot_alert(filters||'{"age_min":44}',true);
  PERFORM pg_temp.ok('Fourth preset refused',pg_temp.denied('select public.pilot_alert(''{}''::jsonb,true)'));
  PERFORM pg_temp.ok('Disable removes preset',public.pilot_alert(filters||'{"age_min":44}',false)->>'enabled'='false');
END $checks$;
RESET ROLE;
SELECT pg_temp.ok('No Premium grant', NOT public.has_active_premium((SELECT uid FROM members WHERE label='viewer')));
SELECT pg_temp.ok('Original preserved once for moderation',(SELECT count(*)=1 AND bool_and(old_body='I would like to meet your family.') FROM private.pilot_edits e JOIN public.messages m ON e.message_id=m.id JOIN pilot_ids ON first_pair=m.match_id));
-- Validate the queue inside this rolled-back test. Never claim a batch of
-- unrelated member alerts or call the live delivery worker.
CREATE TEMP VIEW intro_alerts AS SELECT n.* FROM public.notifications n CROSS JOIN pilot_ids p
 WHERE n.type='pilot_reply' AND n.deep_link='silarah://before-nikah/'||p.first_pair;
SELECT pg_temp.ok('One alert per distinct turn',count(*)=6 AND count(*) FILTER (WHERE read_at IS NULL)=1) FROM intro_alerts;
SELECT pg_temp.ok('No names, answers or message text on lock screen',bool_and(title='Silarah' AND body=private.pilot_reply_copy('en'))) FROM intro_alerts;
SELECT pg_temp.ok('Ten translations',count(distinct private.pilot_reply_copy(lang))=10) FROM unnest(ARRAY['en','hi','ur','ar','de','fr','bn','id','ms','tr']) lang;
SELECT pg_temp.ok('Unsupported locale uses a safe default', private.pilot_reply_copy('unknown')=private.pilot_reply_copy('en'));
SELECT pg_temp.ok('Only latest recipient qualifies',count(*) FILTER (WHERE private.pilot_reply_current(user_id,deep_link))=3) FROM intro_alerts;
INSERT INTO public.notification_prefs(user_id,new_message,quiet_start,quiet_end)
 SELECT uid,false,(now() AT TIME ZONE u.timezone)::time-interval '2 minutes',(now() AT TIME ZONE u.timezone)::time+interval '15 minutes' FROM members m JOIN public.users u ON u.id=m.uid WHERE label='viewer'
 ON CONFLICT(user_id) DO UPDATE SET new_message=false,quiet_start=excluded.quiet_start,quiet_end=excluded.quiet_end;
SELECT pg_temp.ok('Messages switch also controls introduction pushes',
 NOT public.notification_push_enabled((SELECT uid FROM members WHERE label='viewer'),'pilot_reply'));
SELECT public.queue_notification(uid,'pilot_reply','Silarah',private.pilot_reply_copy('hi'),'silarah://before-nikah/'||(SELECT next_pair FROM pilot_ids))
 FROM members WHERE label='viewer';
SELECT pg_temp.ok('Quiet hours delay alert',scheduled_at>now() AND next_attempt_at>=scheduled_at) FROM public.notifications
 WHERE type='pilot_reply' AND deep_link='silarah://before-nikah/'||(SELECT next_pair FROM pilot_ids);
SELECT pg_temp.ok('Calls also respect the quiet window',private.call_in_quiet_hours(uid) AND private.call_quiet_hours_end(uid)>now()) FROM members WHERE label='viewer';
UPDATE public.notification_prefs SET quiet_hours_enabled=false WHERE user_id=(SELECT uid FROM members WHERE label='viewer');
SELECT pg_temp.ok('Quiet off makes held notice due',scheduled_at<=now() AND next_attempt_at<=now() AND NOT deferred_by_quiet_hours)
 FROM public.notifications WHERE type='pilot_reply' AND deep_link='silarah://before-nikah/'||(SELECT next_pair FROM pilot_ids);
SELECT pg_temp.ok('Off also disables the call quiet window',NOT private.call_in_quiet_hours(uid) AND private.call_quiet_hours_end(uid) IS NULL) FROM members WHERE label='viewer';
SELECT pg_temp.ok('Turning quiet hours off never unmutes messages',NOT public.notification_push_enabled(uid,'pilot_reply')) FROM members WHERE label='viewer';
SELECT public.queue_notification(uid,'pilot_reply','Silarah',private.pilot_reply_copy('en'),'silarah://before-nikah/'||(SELECT next_pair FROM pilot_ids))
 FROM members WHERE label='viewer';
SELECT pg_temp.ok('New notice due immediately while off',count(*)=2 AND bool_and(scheduled_at<=now() AND NOT deferred_by_quiet_hours)) FROM public.notifications WHERE type='pilot_reply' AND deep_link='silarah://before-nikah/'||(SELECT next_pair FROM pilot_ids);
UPDATE public.notification_prefs SET quiet_hours_enabled=true WHERE user_id=(SELECT uid FROM members WHERE label='viewer');
SELECT pg_temp.ok('Quiet on restores stored schedule',private.call_in_quiet_hours(uid) AND private.call_quiet_hours_end(uid)>now()) FROM members WHERE label='viewer';
DELETE FROM public.notifications WHERE type='pilot_reply' AND deep_link='silarah://before-nikah/'||(SELECT next_pair FROM pilot_ids);
-- Resuming a quiet window must not pull unrelated work forward. Simulate
-- each case on one isolated fixture, without checking out other users' mail.
DO $windows$
DECLARE
  who uuid := (SELECT uid FROM members WHERE label='viewer');
  link text := 'silarah://before-nikah/'||(SELECT next_pair FROM pilot_ids);
  local_clock time := (SELECT (now() AT TIME ZONE timezone)::time FROM public.users WHERE id=who);
  scenario text;
BEGIN
  UPDATE public.notification_prefs SET quiet_start=local_clock,quiet_end=local_clock+interval '1 hour'
   WHERE user_id=who;
  PERFORM pg_temp.ok('Quiet hours include the start minute',private.call_in_quiet_hours(who));
  UPDATE public.notification_prefs SET quiet_start=local_clock-interval '1 hour',quiet_end=local_clock
   WHERE user_id=who;
  PERFORM pg_temp.ok('Quiet hours exclude the end minute',NOT private.call_in_quiet_hours(who));
  -- Pick a window crossing midnight that includes the current local time.
  UPDATE public.notification_prefs
     SET quiet_start=CASE WHEN local_clock<time '12:00' THEN time '22:00' ELSE time '12:00' END,
         quiet_end=CASE WHEN local_clock<time '12:00' THEN time '12:00' ELSE time '08:00' END
   WHERE user_id=who;
  PERFORM pg_temp.ok('Overnight call window has a future end',
    private.call_in_quiet_hours(who) AND private.call_quiet_hours_end(who)>now());
  FOREACH scenario IN ARRAY ARRAY['read','retry','scheduled'] LOOP
    PERFORM public.queue_notification(who,'pilot_reply','Silarah',private.pilot_reply_copy('en'),link);
    UPDATE public.notifications
       SET read_at=CASE WHEN scenario='read' THEN now() END,
           attempt_count=CASE WHEN scenario='retry' THEN 1 ELSE 0 END,
           deferred_by_quiet_hours=(scenario<>'scheduled')
     WHERE user_id=who AND deep_link=link;
    UPDATE public.notification_prefs SET quiet_hours_enabled=false WHERE user_id=who;
    PERFORM pg_temp.ok('Leave future notification untouched when '||scenario,
      (SELECT count(*)=1 AND bool_and(scheduled_at>now() AND next_attempt_at>now())
       FROM public.notifications WHERE user_id=who AND deep_link=link));
    DELETE FROM public.notifications WHERE user_id=who AND deep_link=link;
    UPDATE public.notification_prefs SET quiet_hours_enabled=true WHERE user_id=who;
  END LOOP;
END $windows$;
DELETE FROM public.notification_prefs WHERE user_id=(SELECT uid FROM members WHERE label='viewer');
DO $test_safety$
BEGIN
  BEGIN
    INSERT INTO public.blocks(blocker_id,blocked_id) SELECT v.uid,m.uid FROM members v CROSS JOIN members m WHERE v.label='viewer' AND m.label='recent_a';
    IF EXISTS(SELECT FROM intro_alerts WHERE private.pilot_reply_current(user_id,deep_link)) THEN RAISE EXCEPTION 'block failed'; END IF;
    RAISE EXCEPTION SQLSTATE 'Z0001';
  EXCEPTION WHEN SQLSTATE 'Z0001' THEN PERFORM pg_temp.ok('Block prevents deferred alert',true);
  END;
  BEGIN
    UPDATE public.matches SET status='closed' WHERE id=(SELECT first_pair FROM pilot_ids);
    IF EXISTS(SELECT FROM intro_alerts) THEN RAISE EXCEPTION 'close failed'; END IF;
    RAISE EXCEPTION SQLSTATE 'Z0001';
  EXCEPTION WHEN SQLSTATE 'Z0001' THEN PERFORM pg_temp.ok('Close removes alerts',true);
  END;
END $test_safety$;
-- Verify the financial boundary in both directions using only a synthetic member.
UPDATE public.users SET subscription_status='active',subscription_expires_at=now()+interval '1 day'
 WHERE id=(SELECT uid FROM members WHERE label='viewer');
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('viewer');
DO $premium$
DECLARE m uuid:=(SELECT first_pair FROM pilot_ids); msg uuid; peer_message uuid; res text;
BEGIN
  PERFORM pg_temp.ok('Premium users never consume free intro',public.pilot_match(m)->>'intro' IS NULL);
  SELECT message_id INTO msg FROM public.send_chat_message(m,'Let us speak after lunch.');
  PERFORM pg_temp.ok('Existing Premium chat still sends',msg IS NOT NULL);
  PERFORM pg_temp.ok('Premium member can edit own message',public.pilot_edit(msg,'Let us speak after lunch.','Let us speak after dinner.')='ok');
  SELECT (x->>'id')::uuid INTO peer_message FROM public.pilot_messages(m) x WHERE x->>'content'='When should our families meet?';
  PERFORM pg_temp.ok('Participant cannot edit the other sender',peer_message IS NOT NULL AND
    pg_temp.denied(format('select public.pilot_edit(%L,%L,%L)',peer_message,'When should our families meet?','Changed by recipient')));
  PERFORM pg_temp.ok('Empty edit refused',public.pilot_edit(msg,'Let us speak after dinner.','  ')='invalid');
  PERFORM pg_temp.ok('Oversize edit refused',public.pilot_edit(msg,'Let us speak after dinner.',repeat('x',2001))='invalid');
  PERFORM pg_temp.ok('Retry of identical text is a no-op',public.pilot_edit(msg,'Let us speak after dinner.','Let us speak after dinner.')='unchanged');
END $premium$;
RESET ROLE;
INSERT INTO private.message_safety_holds(message_id,original_content,original_translations)
 SELECT m.id,m.content,'{}'::jsonb FROM public.messages m JOIN pilot_ids p ON m.match_id=p.first_pair
 WHERE m.sender_id=(SELECT uid FROM members WHERE label='viewer');
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('viewer');
SELECT pg_temp.ok('Safety-held message cannot be edited', pg_temp.denied(format('select public.pilot_edit(%L,%L,%L)',x->>'id',x->>'content','Meet tomorrow')))
 FROM pilot_ids,public.pilot_messages(first_pair) x WHERE x->>'sender_id'=auth.uid()::text;
RESET ROLE;
DELETE FROM private.message_safety_holds h USING public.messages m,pilot_ids p
 WHERE h.message_id=m.id AND m.match_id=p.first_pair AND m.sender_id=(SELECT uid FROM members WHERE label='viewer');
UPDATE public.users SET subscription_status='none',subscription_expires_at=NULL
 WHERE id=(SELECT uid FROM members WHERE label='viewer');
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('viewer');
SELECT pg_temp.ok('Premium expiry locks the history again',pg_temp.denied(format('select public.pilot_messages(%L)',first_pair))) FROM pilot_ids;
RESET ROLE;
UPDATE private.pilot_intros SET until_at=now()-interval '1 minute' WHERE pair=(SELECT first_pair FROM pilot_ids);
SELECT pg_temp.ok('Expiry prevents deferred alerts', NOT EXISTS(SELECT FROM intro_alerts WHERE private.pilot_reply_current(user_id,deep_link)));
-- The second edit must not move the original 15-minute deadline.
UPDATE public.messages SET created_at=clock_timestamp()-interval '14 minutes 59 seconds'
 WHERE match_id=(SELECT first_pair FROM pilot_ids) AND sender_id=(SELECT uid FROM members WHERE label='recent_a');
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('recent_a');
SELECT pg_temp.ok('A reply is still editable at 14 minutes 59 seconds',
  public.pilot_edit((x->>'id')::uuid,x->>'content','Could our families meet on Tuesday?')='ok')
 FROM pilot_ids,public.pilot_messages(first_pair) x WHERE x->>'sender_id'=auth.uid()::text;
RESET ROLE;
UPDATE public.messages SET created_at=clock_timestamp()-interval '15 minutes' WHERE match_id=(SELECT first_pair FROM pilot_ids);
SELECT pg_temp.ok('The last successful edit happened after the original send time',
 bool_and(pilot_edited_at>created_at+interval '14 minutes')) FROM public.messages
 WHERE match_id=(SELECT first_pair FROM pilot_ids) AND sender_id=(SELECT uid FROM members WHERE label='recent_a');
UPDATE private.pilot_alerts SET due_at=now()-interval '1 minute',checked_at=now()-interval '1 hour' WHERE account=(SELECT uid FROM members WHERE label='viewer');
UPDATE public.profiles SET approved_at=now()-interval '10 minutes' WHERE user_id=(SELECT uid FROM members WHERE label='day31');
SET LOCAL request.jwt.claims='{}';
SET LOCAL request.jwt.claim.sub='';
SET LOCAL request.jwt.claim.role='';
SELECT pg_temp.ok('Saved-search scan queues one generic alert',private.pilot_scan()=1);
SELECT pg_temp.ok('Age filter gets no false alert', (SELECT count(*)=2 AND count(available_at)=1 AND bool_and((available_at IS NULL)=(filters ? 'age_min')) FROM private.pilot_alerts WHERE account=(SELECT uid FROM members WHERE label='viewer')));
SELECT pg_temp.ok('Repeated scan does not duplicate',private.pilot_scan()=0);
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('recent_a');
SELECT pg_temp.ok('15 minute boundary refuses edit',pg_temp.denied(format('select public.pilot_edit(%L,%L,%L)',x->>'id',x->>'content','Different text'))) FROM pilot_ids,public.pilot_messages(first_pair) x WHERE x->>'sender_id'=auth.uid()::text;
SELECT pg_temp.ok('Expired introduction hidden',public.pilot_match(first_pair)->>'intro' IS NULL) FROM pilot_ids;
RESET ROLE;
INSERT INTO public.blocks(blocker_id,blocked_id) SELECT v.uid,f.uid FROM members v,members f WHERE v.label='viewer' AND f.label='recent_a';
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('viewer');
SELECT pg_temp.ok('Block closes match tools',pg_temp.denied(format('select public.pilot_match(%L)',first_pair))) FROM pilot_ids;
RESET ROLE;
-- Additional negative cases are scoped to this batch.
RESET ROLE;
SELECT pg_temp.ok('Anonymous callers have no entry point',
 NOT EXISTS(SELECT FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname IN ('private','public') AND p.proname LIKE 'pilot_%' AND has_function_privilege('anon',p.oid,'execute')));
SELECT pg_temp.ok('No client can run scheduler',NOT has_function_privilege('authenticated','private.pilot_scan()','execute'));
SELECT pg_temp.ok('All tables private and RLS enabled',
 (SELECT count(*)=4 AND bool_and(c.relrowsecurity AND NOT has_table_privilege('authenticated',c.oid,'select'))
  FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='private' AND c.relname LIKE 'pilot_%' AND c.relkind='r'));
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('recent_a');
SELECT pg_temp.ok('No other account sees alert settings',public.pilot_alert(NULL)='[]'::jsonb);
SELECT pg_temp.sign_in('viewer');
SELECT pg_temp.ok('Server remembers only opted-in presets',jsonb_array_length(public.pilot_alert(NULL))=2);
SELECT pg_temp.ok('Reading notification badge clears it on the chosen preset only',
 public.pilot_alert(jsonb_build_object('sect',sect))->>'new'='false') FROM members WHERE label='viewer';
RESET ROLE;
UPDATE public.users SET messaging_suspended_until=now()+interval '1 day' WHERE id=(SELECT uid FROM members WHERE label='viewer');
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('recent_b');
SELECT pg_temp.ok('Suspensions stop both sides',pg_temp.denied(format('select public.pilot_match(%L)',next_pair))) FROM pilot_ids;
RESET ROLE;
UPDATE public.users SET messaging_suspended_until=NULL WHERE id=(SELECT uid FROM members WHERE label='viewer');
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('viewer');
DO $p$
DECLARE t integer; m uuid:=(SELECT next_pair FROM pilot_ids); r jsonb;
BEGIN
 FOR t IN 0..6 LOOP
  r:=public.pilot_match(m,'save',t,t%3,true);
  PERFORM pg_temp.ok('Topic '||t||' stays private without reciprocal opt-in',r->'answers'->t->>'other' IS NULL);
 END LOOP;
END $p$;
RESET ROLE;
UPDATE public.matches SET status='closed' WHERE id=(SELECT next_pair FROM pilot_ids);
SELECT pg_temp.ok('Closing match clears answers',NOT EXISTS (SELECT FROM private.pilot_answers WHERE pair=(SELECT next_pair FROM pilot_ids)));
SET LOCAL ROLE authenticated;
SELECT pg_temp.sign_in('viewer');
SELECT pg_temp.ok('Closed matches cannot resume',pg_temp.denied(format('select public.pilot_match(%L)',next_pair))) FROM pilot_ids;
RESET ROLE;
INSERT INTO public.notification_prefs(user_id,new_compatible_profiles) SELECT uid,false FROM members WHERE label='viewer'
 ON CONFLICT (user_id) DO UPDATE SET new_compatible_profiles=false;
UPDATE private.pilot_alerts SET due_at=now(),checked_at=now()-interval '1 hour',available_at=NULL WHERE account=(SELECT uid FROM members WHERE label='viewer');
SET LOCAL request.jwt.claims='{}';
SET LOCAL request.jwt.claim.sub='';
SET LOCAL request.jwt.claim.role='';
SELECT pg_temp.ok('Master opt-out stops alerts',private.pilot_scan()=0 AND NOT EXISTS(
 SELECT FROM private.pilot_alerts WHERE account=(SELECT uid FROM members WHERE label='viewer') AND available_at IS NOT NULL));
SELECT pg_temp.ok('Only the two regular chat messages entered paid history',(SELECT count(*)=2 FROM public.messages m JOIN pilot_ids p ON m.match_id IN (p.first_pair,p.next_pair)));
SELECT n,ok,name FROM t_results ORDER BY n;
ROLLBACK;
