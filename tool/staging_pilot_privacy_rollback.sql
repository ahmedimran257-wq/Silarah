-- Undo only the isolated privacy extension, without removing pilot data.
BEGIN;
DO $guard$ BEGIN
  IF NOT EXISTS(SELECT FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
    AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'Requires staging'; END IF;
END $guard$;


DO $remove$
DECLARE
  source text:=pg_get_functiondef('private.build_personal_data_export(text)'::regprocedure);
  marker constant text:='  v_export := v_export || private.member_pilot_archive();'||chr(10);
BEGIN
  IF cardinality(string_to_array(source,marker))<>2 THEN
    RAISE EXCEPTION 'Unexpected export implementation. Review rollback.';
  END IF;
  EXECUTE replace(source,marker,'');
END $remove$;
DROP FUNCTION private.member_pilot_archive();
SELECT cron.unschedule('india_pilot_expire_introductions');
DROP FUNCTION private.expire_pilot_lines();
DROP INDEX private.pilot_intros_pending_expiry;
DROP FUNCTION public.admin_report_edit_history(uuid);
DO $remove$
DECLARE
  source text:=pg_get_functiondef('public.admin_message_reports_with_holds(integer)'::regprocedure);
  marker constant text:=$marker$      'edit_count',(SELECT count(*) FROM private.pilot_edits e WHERE e.message_id=q.message_id),$marker$||chr(10);
BEGIN
  IF cardinality(string_to_array(source,marker))<>2 THEN
    RAISE EXCEPTION 'Unexpected moderation implementation. Review rollback.';
  END IF;
  EXECUTE replace(source,marker,'');
END $remove$;
NOTIFY pgrst,'reload schema';
COMMIT;
