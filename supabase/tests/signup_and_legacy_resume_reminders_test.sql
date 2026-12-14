-- Real queue and checkout, no FCM dispatch. Run once per session and roll back.
BEGIN;
SET LOCAL statement_timeout = '50s';
SET LOCAL lock_timeout = '5s';
SET LOCAL request.jwt.claims = '{"role":"service_role"}';
SET LOCAL request.jwt.claim.role = 'service_role';
CREATE TEMP TABLE checks(n integer GENERATED ALWAYS AS IDENTITY, ok boolean, name text);
CREATE FUNCTION pg_temp.verify(text, boolean) RETURNS void LANGUAGE sql AS $$
  INSERT INTO checks(name, ok) VALUES ($1, coalesce($2, false));
$$;

CREATE TEMP TABLE cases AS
SELECT label, days_away, step, expected, gen_random_uuid() uid, gen_random_uuid() pid,
  step = 5 AS done, now() - days_away * interval '1 day' AS touched
FROM (VALUES
  ('new', 0.99, 0, null), ('early', 1, 0, 1), ('location', 2, 1, 1),
  ('identity', 3, 2, 1), ('details', 4, 3, 1), ('photo', 1, 4, 1),
  ('late', 5, 3, 5), ('last_window', 13, 4, 5), ('expired', 14, 4, null),
  ('second', 6, 3, 5), ('lifetime_limit', 6, 4, null),
  ('cooldown', 5, 3, null), ('progress', 4, 2, null),
  ('blocked', 2, 3, null), ('shadow', 2, 3, null), ('suspension', 3, 3, null),
  ('deleted', 2, 2, null), ('closing', 2, 3, null), ('guardian', 2, 1, null),
  ('unsubscribed', 2, 4, null), ('unregistered', 2, 0, null),
  ('old_photo', 2, 4, null), ('restricted', 2, 4, null), ('explicit_draft_pause', 2, 3, null),
  ('manual', 50, 5, null), ('manual_recent', 3, 5, null), ('same_time', 8, 5, null),
  ('failed_job', 9, 5, null), ('not_old', 8, 5, null), ('finished_no_photo', 8, 5, null),
  ('legacy', 8, 5, 0), ('legacy_optout', 8, 5, null), ('legacy_ineligible', 8, 5, null),
  ('legacy_already', 8, 5, null), ('legacy_return', 8, 5, null),
  ('quiet', 2, 4, 1), ('quiet_legacy', 8, 5, 0),
  ('cancel_finish', 2, 4, 1), ('cancel_step', 2, 0, 1),
  ('cancel_activity', 2, 1, 1), ('cancel_unsubscribe', 2, 4, 1),
  ('cancel_photo', 8, 5, 0), ('cancel_pause', 8, 5, 0),
  ('cancel_resume', 8, 5, 0), ('cancel_ban', 2, 3, 1),
  ('cancel_lease', 2, 3, 1), ('cancel_stale', 2, 3, 1),
  ('cancel_token', 2, 2, 1), ('cancel_delete', 8, 5, 0)
) v(label,days_away,step,expected);

INSERT INTO auth.users(id,role,aud) SELECT uid,'authenticated','authenticated' FROM cases;
INSERT INTO public.users(id,created_at,gender,country_code,onboarding_completed,onboarding_step,
  preferred_language,timezone,is_banned,is_shadowbanned,deleted_at,deletion_status,
  messaging_suspended_until,account_role,last_nudge_sent_at)
SELECT uid,CASE WHEN done THEN now()-interval '120 days' ELSE touched END,
  CASE WHEN step % 2 = 0 THEN 'female' ELSE 'male' END,'IN',done,step,
  CASE WHEN label='photo' THEN 'hi' ELSE 'en' END,'Asia/Kolkata',label='blocked',label='shadow',
  CASE WHEN label='deleted' THEN now() END,CASE WHEN label='closing' THEN 'pending_deletion' ELSE 'active' END,
  CASE WHEN label='suspension' THEN now()+interval '1 day' END,
  CASE WHEN label='guardian' THEN 'guardian' ELSE 'member' END,
  CASE WHEN label='cooldown' THEN now()-interval '71 hours' END
FROM cases;
INSERT INTO public.profiles(id,user_id,first_name,last_name,gender,date_of_birth,country_code,city_id,
  created_at,updated_at,last_active_at,visibility,onboarding_completed,approved_at)
SELECT pid,uid,'Recovery','Fixture',CASE WHEN step % 2 = 0 THEN 'female' ELSE 'male' END,
  DATE '1996-01-01','IN',(SELECT min(c.id) FROM public.cities c JOIN public.regions r ON r.id=c.region_id
    WHERE r.country_code='IN'),
  CASE WHEN done THEN now()-interval '120 days' ELSE touched END,touched,
  CASE WHEN done AND label <> 'not_old' THEN touched-interval '31 days' ELSE touched END,
  CASE WHEN label='restricted' THEN 'suspended' ELSE 'paused' END,done,
  CASE WHEN done AND label <> 'finished_no_photo' THEN now()-interval '100 days' END
FROM cases WHERE step >= 3;
INSERT INTO public.photos(profile_id,storage_path,order_index,status,admin_approved,nsfw_cleared,moderation_status)
SELECT pid,uid||'/main.jpg',0,'active',true,true,'approved' FROM cases
WHERE (done AND label NOT IN ('legacy_ineligible','finished_no_photo')) OR label='old_photo';
INSERT INTO public.user_fcm_tokens(user_id,device_id,fcm_token,platform)
SELECT uid,'fixture-'||uid,'fixture-'||uid,'android' FROM cases WHERE label <> 'unregistered';
INSERT INTO public.notification_prefs(user_id,inactive_nudge,quiet_start,quiet_end)
SELECT uid,label NOT IN ('unsubscribed','legacy_optout'),
  CASE WHEN label LIKE 'quiet%' THEN (now() AT TIME ZONE 'Asia/Kolkata')::time-interval '1 hour' ELSE time '00:00' END,
  CASE WHEN label LIKE 'quiet%' THEN (now() AT TIME ZONE 'Asia/Kolkata')::time+interval '1 hour' ELSE time '00:00' END
FROM cases ON CONFLICT (user_id) DO UPDATE SET inactive_nudge=excluded.inactive_nudge,
  quiet_start=excluded.quiet_start,quiet_end=excluded.quiet_end;

-- Subtransactions have separate xmins even though now() is identical.
-- Simulate a failed worker and the old worker separately from manual
-- pauses. The ordinary photo and profile triggers stay enabled.
DO $$
BEGIN
  UPDATE public.profiles SET visibility='paused'
    WHERE id=(SELECT pid FROM cases WHERE label='failed_job');
  INSERT INTO private.job_runs(job_name,status,finished_at)
  VALUES ('hide_inactive_profiles_daily','failed',now());
EXCEPTION WHEN others THEN RAISE;
END; $$;
DO $$
BEGIN
  UPDATE public.profiles SET visibility='paused' WHERE id IN
    (SELECT pid FROM cases WHERE done AND label NOT IN ('same_time','manual','manual_recent','failed_job'));
  INSERT INTO private.job_runs(job_name,status,finished_at)
  VALUES ('hide_inactive_profiles_daily','completed',now());
EXCEPTION WHEN others THEN RAISE;
END; $$;
INSERT INTO private.member_recovery(user_id,auto_paused_at)
SELECT DISTINCT user_id,paused_at FROM private.proven_inactivity_pauses JOIN cases ON uid=user_id;
SELECT pg_temp.verify('Legacy proof captured',
  EXISTS(SELECT FROM private.member_recovery JOIN cases ON uid=user_id WHERE label='legacy'));
SELECT pg_temp.verify('No evidence for manually paused, coincident, too recent or failed job',
  NOT EXISTS(SELECT FROM private.member_recovery JOIN cases ON uid=user_id
             WHERE label IN ('same_time','not_old','manual','manual_recent','failed_job')));
INSERT INTO private.member_recovery(user_id,signup_milestone,queued_at)
SELECT uid,CASE WHEN label='second' THEN 1 ELSE 5 END,now()-interval '4 days' FROM cases
WHERE label IN ('second','lifetime_limit');
UPDATE private.member_recovery SET invited_at=now()-interval '5 days'
WHERE user_id=(SELECT uid FROM cases WHERE label='legacy_already');
INSERT INTO public.user_presence(user_id,last_seen_at,app_state,platform,updated_at)
SELECT uid,now(),'background','android',now() FROM cases WHERE label='legacy_return';
UPDATE public.users SET onboarding_step=3 WHERE id=(SELECT uid FROM cases WHERE label='progress');
UPDATE public.profiles SET visibility='paused' WHERE id=(SELECT pid FROM cases WHERE label='explicit_draft_pause');

SELECT pg_temp.verify('Registered notification settings honored by both types',
  NOT public.notification_push_enabled(uid,'signup_reminder')
  AND NOT public.notification_push_enabled(uid,'resume_invite')) FROM cases WHERE label='unsubscribed';
SELECT pg_temp.verify('Distinct localized copy for '||kind||' at '||step||' day '||day,
  count(distinct private.recovery_message(lang,kind,step,day))=10)
FROM (VALUES('signup_reminder',1,1),('signup_reminder',4,1),('signup_reminder',3,5),('resume_invite',5,0)) k(kind,step,day)
CROSS JOIN unnest(ARRAY['ar','bn','de','en','fr','hi','id','ms','tr','ur']) lang GROUP BY kind,step,day;
SELECT pg_temp.verify('Regional language and fallback',
  private.recovery_message(' HI-in ','signup_reminder',4,1)=private.recovery_message('hi','signup_reminder',4,1)
  AND private.recovery_message(NULL,'resume_invite',5,0)=private.recovery_message('en','resume_invite',5,0));

SELECT private.process_member_reminders(500);
SELECT private.process_member_reminders(500);
SELECT pg_temp.verify('Eligibility and deduplication '||c.label,
  CASE WHEN c.expected IS NULL THEN count(n.id)=0
       ELSE count(n.id)=1 AND bool_and(n.deep_link='silarah://profile' AND n.title='Silarah'
         AND n.type=CASE WHEN c.done THEN 'resume_invite' ELSE 'signup_reminder' END
         AND n.body=private.recovery_message(u.preferred_language,n.type,c.step,c.expected)) END)
FROM cases c JOIN public.users u ON u.id=c.uid
LEFT JOIN public.notifications n ON n.user_id=c.uid AND n.type IN ('resume_invite','signup_reminder')
GROUP BY c.label,c.expected ORDER BY c.label;
SELECT pg_temp.verify('Both quiet reminders deferred by an hour',
 (SELECT count(*)=2 FROM public.notifications n JOIN cases c ON c.uid=n.user_id
  WHERE c.label LIKE 'quiet%' AND n.scheduled_at=now()+interval '1 hour'
    AND n.type IN ('resume_invite','signup_reminder')));
SELECT pg_temp.verify('The worker never resumed a profile',
 NOT EXISTS(SELECT FROM public.profiles p JOIN cases c ON c.uid=p.user_id WHERE p.visibility='visible'));
SELECT pg_temp.verify('Manual pauses untouched and no cooldown consumed',
 NOT EXISTS(SELECT FROM public.users u JOIN cases c ON u.id=c.uid
  WHERE label LIKE 'manual%' AND u.last_inactive_nudge_at IS NOT NULL));

-- Exercise state changes after enqueue and before the actual dispatcher.
UPDATE public.users SET onboarding_completed=true,onboarding_step=5
WHERE id=(SELECT uid FROM cases WHERE label='cancel_finish');
UPDATE public.users SET onboarding_step=1 WHERE id=(SELECT uid FROM cases WHERE label='cancel_step');
INSERT INTO public.user_presence(user_id,last_seen_at,app_state,platform,updated_at)
SELECT uid,now(),'foreground','android',now() FROM cases WHERE label='cancel_activity';
UPDATE public.notification_prefs SET inactive_nudge=false
WHERE user_id IN (SELECT uid FROM cases WHERE label IN ('cancel_unsubscribe','cancel_lease'));
UPDATE public.photos SET admin_approved=false
WHERE profile_id=(SELECT pid FROM cases WHERE label='cancel_photo');
UPDATE public.profiles SET visibility='visible' WHERE id=(SELECT pid FROM cases WHERE label='cancel_resume');

-- The same member explicitly choosing pause after the old job overrides
-- any invitation. Use the real authenticated Settings RPC.
SELECT set_config('request.jwt.claims', jsonb_build_object('role','authenticated','sub',uid)::text,true),
       set_config('request.jwt.claim.role','authenticated',true),
       set_config('request.jwt.claim.sub',uid::text,true) FROM cases WHERE label='cancel_pause';
SET LOCAL ROLE authenticated;
SELECT * FROM public.set_profile_pause(true);
RESET ROLE;
SET LOCAL request.jwt.claim.sub = '';
SET LOCAL request.jwt.claim.role = 'service_role';
SET LOCAL request.jwt.claims = '{"role":"service_role"}';
SELECT pg_temp.verify('Settings revoked legacy proof even on a repeated pause',
 (SELECT auto_paused_at IS NULL FROM private.member_recovery JOIN cases ON user_id=uid WHERE label='cancel_pause'));

UPDATE public.users SET is_banned=true WHERE id=(SELECT uid FROM cases WHERE label='cancel_ban');
UPDATE public.users SET deletion_status='pending_deletion' WHERE id=(SELECT uid FROM cases WHERE label='cancel_delete');
DELETE FROM public.user_fcm_tokens WHERE user_id=(SELECT uid FROM cases WHERE label='cancel_token');
UPDATE public.notifications SET delivery_status='processing',processing_at=now()-interval '10 minutes',lease_token=gen_random_uuid()
WHERE type='signup_reminder' AND user_id=(SELECT uid FROM cases WHERE label='cancel_lease');
UPDATE public.notifications SET created_at=now()-interval '25 hours'
WHERE type='signup_reminder' AND user_id=(SELECT uid FROM cases WHERE label='cancel_stale');
UPDATE private.member_recovery SET queued_at=now()-interval '25 hours'
WHERE user_id=(SELECT uid FROM cases WHERE label='cancel_stale');
SELECT public.queue_notification(uid,'new_message','Fixture','Unrelated notification','silarah://chat')
FROM cases WHERE label='cancel_step';
CREATE TEMP TABLE leased AS SELECT id,user_id,type FROM public.checkout_notifications(100);
SELECT pg_temp.verify('Checkout '||c.label,
  CASE WHEN c.label LIKE 'cancel_%' THEN n.id IS NULL
       WHEN c.label LIKE 'quiet%' THEN n.delivery_status='pending' AND l.id IS NULL
       ELSE l.id IS NOT NULL AND n.delivery_status='processing' END)
FROM cases c LEFT JOIN public.notifications n ON c.uid=n.user_id AND n.type IN ('signup_reminder','resume_invite')
LEFT JOIN leased l ON l.id=n.id WHERE c.expected IS NOT NULL ORDER BY c.label;
SELECT pg_temp.verify('Unrelated message still leased',
 EXISTS(SELECT FROM leased JOIN cases ON uid=user_id WHERE label='cancel_step' AND type='new_message'));
SELECT pg_temp.verify('Manual record never changed during checkout',
 (SELECT bool_and(visibility='paused' AND last_inactive_nudge_at IS NULL)
  FROM cases JOIN public.users u ON uid=u.id JOIN public.profiles p ON pid=p.id WHERE label LIKE 'manual%'));

-- Simulate expiry of the ordinary cooldown and removal of old inbox rows.
-- Lifetime caps must not depend on keeping the notification history.
DELETE FROM public.notifications WHERE user_id IN (SELECT uid FROM cases WHERE label IN ('legacy','second','late'));
UPDATE public.users SET last_inactive_nudge_at=now()-interval '4 days'
WHERE id IN (SELECT uid FROM cases WHERE label IN ('legacy','second','late'));
UPDATE private.member_recovery SET queued_at=now()-interval '4 days'
WHERE user_id IN (SELECT uid FROM cases WHERE label IN ('legacy','second','late'));
SELECT private.process_member_reminders(500);
SELECT pg_temp.verify('No retries of invitation or final signup reminder after pruning',
 NOT EXISTS(SELECT FROM public.notifications JOIN cases ON uid=user_id
            WHERE label IN ('legacy','second','late') AND type IN ('resume_invite','signup_reminder')));
SELECT pg_temp.verify('Private state, audience, evidence and enqueue function restricted',
 NOT has_table_privilege('authenticated','private.member_recovery','SELECT')
 AND NOT has_table_privilege('anon','private.member_recovery_audience','SELECT')
 AND NOT has_table_privilege('authenticated','private.proven_inactivity_pauses','SELECT')
 AND NOT has_function_privilege('authenticated','private.queue_member_recovery(integer)','EXECUTE')
 AND NOT has_function_privilege('anon','private.queue_member_recovery(integer)','EXECUTE'));
SELECT pg_temp.verify('Only the original daily schedule and no auto-pause',
 (SELECT count(*)=1 FROM cron.job WHERE jobname='process_member_reminders_daily' AND active)
 AND NOT EXISTS(SELECT FROM cron.job WHERE jobname='hide_inactive_profiles_daily')
 AND to_regprocedure('public.hide_inactive_profiles()') IS NULL);

SELECT '1..' || count(*) FROM checks;
SELECT (CASE WHEN ok THEN 'ok ' ELSE 'not ok ' END) || n || ' - ' || name FROM checks ORDER BY n;
SELECT n,ok,name FROM checks ORDER BY n;
ROLLBACK;
