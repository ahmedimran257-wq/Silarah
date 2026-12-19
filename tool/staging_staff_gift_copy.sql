-- Staging only. Preserve the super-admin check, entitlement, audit and deep link.
DO $guard$ BEGIN
  IF NOT EXISTS(SELECT FROM vault.decrypted_secrets WHERE name='silarah_supabase_url'
    AND split_part(split_part(decrypted_secret,'://',2),'.',1)='ykmgkrveucslglxvcyss')
    THEN RAISE EXCEPTION 'Requires staging'; END IF;
END $guard$;


CREATE OR REPLACE FUNCTION private.staff_gift_copy(lang text, days integer)
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path='' AS $copy$
  SELECT CASE split_part(replace(lower(lang),'_','-'),'-',1)
    WHEN 'en' THEN ARRAY['Complimentary Premium','Your complimentary Premium is active. Open the app to see when it ends. Days of access · '||days::text]
    WHEN 'hi' THEN ARRAY['निःशुल्क प्रीमियम','आपका निःशुल्क प्रीमियम चालू है। समाप्ति की तारीख देखने के लिए ऐप खोलें। प्रीमियम के दिन · '||days::text]
    WHEN 'ur' THEN ARRAY['مفت پریمیم','آپ کا مفت پریمیم فعال ہے۔ ختم ہونے کی تاریخ دیکھنے کے لیے ایپ کھولیں۔ پریمیم کے دن · '||days::text]
    WHEN 'ar' THEN ARRAY['بريميوم مجانًا','تم تفعيل بريميوم مجانًا. افتح التطبيق لمعرفة موعد انتهاء الهدية. عدد أيام الاشتراك · '||days::text]
    WHEN 'bn' THEN ARRAY['বিনামূল্যে প্রিমিয়াম','আপনার বিনামূল্যের প্রিমিয়াম চালু হয়েছে। মেয়াদ দেখতে অ্যাপ খুলুন। প্রিমিয়ামের দিনসংখ্যা · '||days::text]
    WHEN 'id' THEN ARRAY['Premium gratis','Premium gratis Anda sudah aktif. Buka aplikasi untuk melihat masa berlakunya. Jumlah hari · '||days::text]
    WHEN 'ms' THEN ARRAY['Premium percuma','Premium percuma anda sudah aktif. Buka aplikasi untuk melihat tarikh tamatnya. Bilangan hari · '||days::text]
    WHEN 'tr' THEN ARRAY['Ücretsiz Premium','Ücretsiz Premium erişiminiz başladı. Bitiş tarihini görmek için uygulamayı açın. Gün sayısı · '||days::text]
    WHEN 'de' THEN ARRAY['Kostenloses Premium','Dein kostenloser Premiumzugang ist aktiv. In der App siehst du, wann er endet. Anzahl der Tage · '||days::text]
    WHEN 'fr' THEN ARRAY['Premium offert','Votre accès Premium offert est actif. Ouvrez l’application pour voir sa date de fin. Nombre de jours · '||days::text]
    ELSE ARRAY['Complimentary Premium','Your complimentary Premium is active. Open the app to see when it ends. Days of access · '||days::text]
  END
$copy$;
REVOKE ALL ON FUNCTION private.staff_gift_copy(text,integer) FROM PUBLIC,anon,authenticated;
DO $install$
DECLARE
  old_text text := $before$    'You have Silarah Premium',
    CASE WHEN p_days = 1 THEN 'The Silarah team gave you 1 day of Premium. All Premium features are unlocked.'
         ELSE format('The Silarah team gave you %s days of Premium. All Premium features are unlocked.', p_days) END,
$before$;
  new_text text := $after$    (private.staff_gift_copy((SELECT preferred_language FROM public.users WHERE id=p_user_id),p_days))[1],
    (private.staff_gift_copy((SELECT preferred_language FROM public.users WHERE id=p_user_id),p_days))[2],
$after$;
  source text:=pg_get_functiondef('public.admin_grant_test_premium(uuid,integer,text)'::regprocedure);
BEGIN
  IF position(old_text IN source)=0 OR position('public.is_active_admin' IN source)=0 THEN
    RAISE EXCEPTION 'Unexpected staff grant version';
  END IF;
  source:=replace(source,old_text,new_text);
  source:=replace(source,'Test Premium lasts 1 to 7 days; grant again to extend','Choose 1 to 7 days of complimentary Premium');
  source:=replace(source,'Only an active, unbanned member can receive test Premium','Only active members in good standing can receive complimentary Premium');
  EXECUTE source;
END $install$;
