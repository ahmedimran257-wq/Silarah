-- Run as one transaction. Real reminder/checkout functions, no dispatch,
-- no persisted members, queued messages or scheduler changes.
BEGIN;
SET LOCAL statement_timeout = '45s';
SET LOCAL lock_timeout = '5s';
SET LOCAL request.jwt.claims = '{"role":"service_role"}';
SET LOCAL request.jwt.claim.role = 'service_role';

CREATE TEMP TABLE checks(n integer GENERATED ALWAYS AS IDENTITY, ok boolean, name text);
CREATE FUNCTION pg_temp.check_result(p_name text, p_ok boolean) RETURNS void LANGUAGE sql AS $$
  INSERT INTO checks(name, ok) VALUES (p_name, coalesce(p_ok, false));
$$;

-- expected is the one due milestone, or NULL when no away reminder is due.
CREATE TEMP TABLE cases AS
SELECT label, away, expected, gen_random_uuid() AS uid, gen_random_uuid() AS pid
FROM (VALUES
  ('early', interval '71 hours 59 minutes', NULL),
  ('day3', '3 days', 3), ('day7', '7 days', 7), ('day14', '14 days', 14),
  ('complete', '14 days', NULL), ('day30', '30 days', 30), ('day60', '60 days', 60),
  ('day90', '90 days', 90), ('day120', '120 days', 120), ('late', '178 days', 150),
  ('month_gap', '120 days', NULL), ('month_jitter', '120 days', 120),
  ('old7', '8 days', NULL), ('return_cycle', '3 days', 3), ('unknown', NULL, NULL),
  ('tip_gap', '3 days', NULL), ('paused', '60 days', NULL), ('optout', '3 days', NULL),
  ('guardian', '7 days', NULL), ('secondary', '7 days', NULL), ('no_photo', '30 days', NULL),
  ('unapproved', '7 days', NULL), ('unfinished', '7 days', NULL), ('banned', '7 days', NULL),
  ('shadow', '7 days', NULL), ('deleted', '7 days', NULL), ('closing', '7 days', NULL),
  ('suspended', '7 days', NULL), ('quiet', '7 days', 7), ('returned', '30 days', 30),
  ('now_paused', '14 days', 14), ('now_optout', '14 days', 14), ('lost_photo', '7 days', 7),
  ('obsolete', '7 days', 7), ('boost', '1 day', NULL), ('free', '1 day', NULL),
  ('tip_paused', '1 day', NULL), ('tip_active', '1 day', NULL)
) s(label, away, expected);

INSERT INTO auth.users(id, role, aud) SELECT uid,'authenticated','authenticated' FROM cases;
INSERT INTO public.users(id, gender, country_code, onboarding_completed, preferred_language, timezone,
  last_inactive_nudge_at, last_nudge_sent_at, is_banned, is_shadowbanned, deleted_at,
  account_role, deletion_status, messaging_suspended_until, subscription_status, subscription_expires_at)
SELECT uid, 'female', 'IN', label <> 'unfinished', CASE WHEN label='day7' THEN 'hi' ELSE 'en' END,
  'Asia/Kolkata',
  CASE label WHEN 'day7' THEN now() - interval '4 days'
             WHEN 'month_gap' THEN now() - interval '8 days'
             WHEN 'month_jitter' THEN now() - interval '30 days' + interval '12 milliseconds'
             WHEN 'old7' THEN now() - interval '1 day'
             WHEN 'return_cycle' THEN now() - interval '5 days' END,
  CASE WHEN label='tip_gap' THEN now() - interval '1 day' END,
  label='banned', label='shadow', CASE WHEN label='deleted' THEN now() END,
  CASE WHEN label='guardian' THEN 'guardian' ELSE 'member' END,
  CASE WHEN label='closing' THEN 'pending_deletion' ELSE 'active' END,
  CASE WHEN label='suspended' THEN now() + interval '1 day' END,
  CASE WHEN label='boost' THEN 'active' ELSE 'none' END,
  CASE WHEN label='boost' THEN now() + interval '1 day' END
FROM cases;

INSERT INTO public.profiles(id,user_id,first_name,last_name,gender,date_of_birth,country_code,city_id,
  onboarding_completed,visibility,approved_at,last_active_at,boost_last_activated_at)
SELECT pid,uid,'Reminder','Fixture','female',DATE '1996-01-01','IN',
  (SELECT min(c.id) FROM public.cities c JOIN public.regions r ON r.id=c.region_id WHERE r.country_code='IN'),
  label <> 'unfinished',CASE WHEN label='paused' THEN 'paused' ELSE 'visible' END,
  CASE WHEN label <> 'unapproved' THEN now() - interval '200 days' END,
  now() - away, CASE WHEN label IN ('free','boost') THEN now() - interval '8 days' END
FROM cases;
INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
SELECT pid,uid||'/main.jpg',CASE WHEN label='secondary' THEN 1 ELSE 0 END,'active',true,true,'approved'
FROM cases WHERE label <> 'no_photo'
UNION ALL SELECT pid,uid||'/extra.jpg',1,'active',true,true,'approved' FROM cases WHERE label='complete';

-- Build a real 100% profile through the normal scoring trigger.
INSERT INTO public.income_brackets(id, country_code, rank, label_en)
  SELECT -362,'IN',1,'Fixture' WHERE NOT EXISTS (SELECT FROM public.income_brackets WHERE country_code='IN');
INSERT INTO public.profile_preferences(profile_id, preferred_age_min, preferred_age_max)
  SELECT pid,25,35 FROM cases WHERE label='complete'
  ON CONFLICT (profile_id) DO UPDATE SET preferred_age_min=25, preferred_age_max=35;
UPDATE public.profiles SET bio=repeat('A',60), deen_level='moderate', prays_five_daily=true,
  education_level='graduate', profession='Teacher', family_type='nuclear', parents_status='both_alive',
  income_bracket=(SELECT min(id) FROM public.income_brackets WHERE country_code='IN'), languages=ARRAY['en']
WHERE id=(SELECT pid FROM cases WHERE label='complete');
SELECT pg_temp.check_result('Complete fixture really scored 100',
  (SELECT completeness_score=100 FROM public.profiles JOIN cases ON id=pid WHERE label='complete'));

INSERT INTO public.notification_prefs(user_id,inactive_nudge,quiet_start,quiet_end)
SELECT uid,label <> 'optout',
  CASE WHEN label='quiet' THEN (now() AT TIME ZONE 'Asia/Kolkata')::time - interval '1 hour' ELSE time '00:00' END,
  CASE WHEN label='quiet' THEN (now() AT TIME ZONE 'Asia/Kolkata')::time + interval '1 hour' ELSE time '00:00' END
FROM cases ON CONFLICT (user_id) DO UPDATE SET inactive_nudge=excluded.inactive_nudge,
  quiet_start=excluded.quiet_start,quiet_end=excluded.quiet_end;

SELECT pg_temp.check_result('Existing daily job still scheduled once',
  (SELECT count(*)=1 FROM cron.job WHERE jobname='process_member_reminders_daily' AND active));
SELECT pg_temp.check_result('No inactivity auto-pause RPC', to_regprocedure('public.hide_inactive_profiles()') IS NULL);
SELECT pg_temp.check_result('All 10 languages have distinct copy for day ' || d,
  count(DISTINCT private.inactivity_reminder_body(lang,d))=10)
FROM unnest(ARRAY[3,7,14,30,60,90,120]) d
CROSS JOIN unnest(ARRAY['ar','bn','de','en','fr','hi','id','ms','tr','ur']) lang GROUP BY d;
SELECT pg_temp.check_result('Regional language and English fallback',
  private.inactivity_reminder_body(' HI-IN ',7)=private.inactivity_reminder_body('hi',7)
  AND private.inactivity_reminder_body(NULL,7)=private.inactivity_reminder_body('en',7)
  AND private.inactivity_reminder_body('xx',7)=private.inactivity_reminder_body('en',7));
SELECT pg_temp.check_result('Profile tips only before the inactivity window',
  (SELECT private.profile_nudge_audience(uid) FROM cases WHERE label='early')
  AND NOT (SELECT private.profile_nudge_audience(uid) FROM cases WHERE label='day3'));
SELECT pg_temp.check_result('First run acquired the job lock',
  private.process_member_reminders(2000)->>'busy'='false');
SELECT pg_temp.check_result('Repeated run sends no duplicates',
  private.process_member_reminders(2000)->>'inactive'='0');

SELECT pg_temp.check_result('Reminder eligibility and destination - ' || c.label,
  CASE WHEN expected IS NULL THEN count(n.id)=0 ELSE
    count(n.id)=1 AND bool_and(n.title='Silarah'
      AND n.body=private.inactivity_reminder_body(u.preferred_language,expected)
      AND n.deep_link=CASE WHEN expected=14 THEN 'silarah://complete-profile'
                           WHEN expected>=30 THEN 'silarah://profile' ELSE 'silarah://discover' END
      AND u.last_inactive_nudge_at=now()) END)
FROM cases c JOIN public.users u ON u.id=c.uid
LEFT JOIN public.notifications n ON n.user_id=c.uid AND n.type='inactive_nudge'
GROUP BY c.label,c.expected ORDER BY c.label;
SELECT pg_temp.check_result('Quiet hours defer delivery by one hour',
  (SELECT scheduled_at=now()+interval '1 hour' FROM public.notifications JOIN cases ON user_id=uid
    WHERE label='quiet' AND type='inactive_nudge'));
SELECT pg_temp.check_result('Weekly boost remains Premium only',
  (SELECT array_agg(label)=ARRAY['boost'] FROM public.notifications JOIN cases ON user_id=uid WHERE type='boost_ready'));

-- Change eligibility after queueing, before the real lease/checkout function.
SELECT public.dispatch_profile_nudge(uid) FROM cases WHERE label IN ('tip_active','tip_paused');
SELECT pg_temp.check_result('Active profile tips queued normally',
  (SELECT count(*)=2 FROM public.notifications JOIN cases ON user_id=uid
    WHERE label IN ('tip_active','tip_paused') AND type='profile_nudge'));
UPDATE public.profiles SET visibility='paused' WHERE id=(SELECT pid FROM cases WHERE label='tip_paused');
SELECT set_config('request.jwt.claims', jsonb_build_object('role','authenticated','sub',uid)::text,true),
       set_config('request.jwt.claim.role','authenticated',true),
       set_config('request.jwt.claim.sub',uid::text,true) FROM cases WHERE label='returned';
SET LOCAL ROLE authenticated;
SELECT public.record_user_presence('foreground','android');
RESET ROLE;
SET LOCAL request.jwt.claim.sub = '';
SET LOCAL request.jwt.claim.role = 'service_role';
SET LOCAL request.jwt.claims = '{"role":"service_role"}';
SELECT pg_temp.check_result('Android foreground refreshes the last visit',
  (SELECT last_active_at=now() FROM public.profiles JOIN cases ON id=pid WHERE label='returned'));
UPDATE public.profiles SET visibility='paused' WHERE id=(SELECT pid FROM cases WHERE label='now_paused');
UPDATE public.notification_prefs SET inactive_nudge=false WHERE user_id=(SELECT uid FROM cases WHERE label='now_optout');
UPDATE public.photos SET admin_approved=false WHERE profile_id=(SELECT pid FROM cases WHERE label='lost_photo');
UPDATE public.notifications SET created_at=now()-interval '1 day'
  WHERE user_id=(SELECT uid FROM cases WHERE label='obsolete') AND type='inactive_nudge';
SELECT pg_temp.check_result('Returning member does not immediately get a profile tip',
  NOT (SELECT private.profile_nudge_audience(uid) FROM cases WHERE label='returned'));
SELECT public.queue_notification(uid,'new_message','Fixture','Unrelated notification','silarah://chat')
  FROM cases WHERE label='returned';
CREATE TEMP TABLE leased AS SELECT id,user_id,type FROM public.checkout_notifications(100);
SELECT pg_temp.check_result('Only the still active account gets its queued profile tip',
  (SELECT array_agg(label)=ARRAY['tip_active'] FROM leased JOIN cases ON user_id=uid WHERE type='profile_nudge'));
SELECT pg_temp.check_result('Never dispatch stale reminders and respect quiet hours',
  NOT EXISTS (SELECT FROM leased JOIN cases ON user_id=uid WHERE type='inactive_nudge'
    AND label IN ('returned','quiet','now_paused','now_optout','lost_photo','obsolete')));
SELECT pg_temp.check_result('Stale reminders removed from queue',
  NOT EXISTS (SELECT FROM public.notifications JOIN cases ON user_id=uid WHERE type='inactive_nudge'
    AND label IN ('returned','now_paused','now_optout','lost_photo','obsolete')));
SELECT pg_temp.check_result('Quiet reminder retained for delivery later',
  EXISTS (SELECT FROM public.notifications JOIN cases ON user_id=uid WHERE type='inactive_nudge'
    AND label='quiet' AND delivery_status='pending'));
SELECT pg_temp.check_result('Normal reminders leased once',
  (SELECT count(*) FROM leased JOIN cases ON user_id=uid WHERE type='inactive_nudge') =
  (SELECT count(*)-6 FROM cases WHERE expected IS NOT NULL));
SELECT pg_temp.check_result('Unrelated notification still leased',
  EXISTS (SELECT FROM leased JOIN cases ON user_id=uid WHERE type='new_message' AND label='returned'));
SELECT pg_temp.check_result('Manual pauses preserved and old profiles stay visible',
  (SELECT bool_and(visibility=CASE WHEN label IN ('paused','now_paused') THEN 'paused' ELSE 'visible' END)
   FROM public.profiles JOIN cases ON id=pid WHERE label IN ('paused','now_paused','day30','day90','late')));
SELECT pg_temp.check_result('Private reminder data inaccessible to app clients',
  NOT has_table_privilege('authenticated','private.inactivity_reminder_audience','SELECT')
  AND NOT has_table_privilege('anon','private.inactivity_reminder_audience','SELECT')
  AND NOT has_function_privilege('authenticated','private.process_member_reminders(integer)','EXECUTE'));

SELECT '1..' || count(*) FROM checks;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM checks ORDER BY n;
SELECT n,ok,name FROM checks ORDER BY n;
ROLLBACK;
