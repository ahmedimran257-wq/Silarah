-- Staging only. Kept separate from production migrations.
DO $guard$ BEGIN
  IF NOT EXISTS(SELECT FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
    AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'Requires staging'; END IF;
END $guard$;


-- The ordinary worker wakes on INSERT. Turning off Quiet Hours releases a
-- deferred row via UPDATE. Use the same throttled worker for that transition.
CREATE TRIGGER pilot_wake_on_release AFTER UPDATE OF deferred_by_quiet_hours ON public.notifications
FOR EACH ROW WHEN (OLD.deferred_by_quiet_hours AND NOT NEW.deferred_by_quiet_hours
 AND NEW.delivery_status='pending' AND NEW.sent_at IS NULL)
EXECUTE FUNCTION private.wake_notification_dispatch();

-- A received interest can be a first encounter. Keep prior relationships
-- behind suggestions without telling the member they saw an unseen card.
DO $guard$
DECLARE
 feed text:=pg_get_functiondef('public.get_discovery_feed(uuid,double precision,uuid,integer,jsonb)'::regprocedure);
 page text:=pg_get_functiondef('public.get_discovery_feed_page(uuid,double precision,uuid,integer,jsonb,boolean)'::regprocedure);
 before_feed text:=$old$WHEN v_mode='continuous' AND NOT s.fresh_candidate THEN -256.0$old$;
 before_page text:=$old$CASE WHEN p_filters->>'browse_mode'='continuous' AND feed.rank_score < -128$old$;
BEGIN
 IF position(before_feed IN feed)=0 OR position(before_page IN page)=0 THEN
    RAISE EXCEPTION 'Unexpected Discovery version';
 END IF;
 EXECUTE replace(feed,before_feed,$new$WHEN v_mode='continuous' AND NOT s.fresh_candidate AND s.prior_seen_at IS NULL THEN -384.0
             WHEN v_mode='continuous' AND NOT s.fresh_candidate THEN -256.0$new$);
 EXECUTE replace(page,before_page,$new$CASE WHEN p_filters->>'browse_mode'='continuous' AND feed.rank_score < -256 THEN '{}'::jsonb
         WHEN p_filters->>'browse_mode'='continuous' AND feed.rank_score < -128$new$);
END $guard$;
