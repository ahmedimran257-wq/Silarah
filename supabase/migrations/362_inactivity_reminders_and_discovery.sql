-- Inactivity changes ranking and reminder timing only. Never infer why an
-- existing profile was paused. Only its owner may choose to resume it.
DO $migration$
DECLARE
  old_job bigint;
BEGIN
  FOR old_job IN SELECT jobid FROM cron.job WHERE jobname = 'hide_inactive_profiles_daily'
  LOOP
    PERFORM cron.unschedule(old_job);
  END LOOP;
END;
$migration$;

DROP FUNCTION IF EXISTS public.hide_inactive_profiles();

-- Keep the same RPC, mutual preferences, named locations, filters, two-hour
-- boost and score/id cursor. Allocate 8 of the old 18 quality points to live
-- activity so an idle profile ages even when its stored rank is not updated.
-- Use the precise timestamp internally, still return only the rounded value.
DO $migration$
DECLARE
  feed regprocedure := 'public.get_discovery_feed(uuid,double precision,uuid,integer,jsonb)';
  definition text := replace(pg_get_functiondef(feed), E'\r\n', E'\n');
  photo text := $old$WHERE ph.profile_id = p.id
        AND ph.admin_approved = true
        AND ph.nsfw_cleared = true$old$;
  activity text := 'dp.last_active_at,';
  weight text := '+ s.quality_score * 0.18';
BEGIN
  IF strpos(definition, photo) = 0 OR strpos(definition, weight) = 0
     OR strpos(definition, activity) = 0 THEN
    RAISE EXCEPTION 'Unexpected discovery feed definition';
  END IF;
  -- Require the same safe primary photo for the viewer as for each card.
  definition := replace(definition, photo, photo || $new$
        AND ph.status = 'active'
        AND ph.order_index = 0$new$);
  definition := replace(definition, activity, activity || $new$
      candidate_profile.last_active_at AS activity_at,$new$);
  EXECUTE replace(definition, weight, $new$+ s.quality_score * 0.10
        + CASE
            WHEN s.activity_at >= now() - interval '1 day'   THEN 8.0
            WHEN s.activity_at >= now() - interval '7 days'  THEN 6.0
            WHEN s.activity_at >= now() - interval '30 days' THEN 4.0
            WHEN s.activity_at >= now() - interval '90 days' THEN 2.0
            ELSE 0.0
          END$new$);
END;
$migration$;

-- Pick only the latest milestone. A missed daily run never creates a
-- backlog of earlier reminders. After day 60 the cadence remains monthly.
-- Use the same eligibility at enqueue and at checkout after any quiet hours.
CREATE VIEW private.inactivity_reminder_audience AS
SELECT u.id AS user_id, p.last_active_at, step.day_number,
       p.last_active_at + step.day_number * interval '24 hours' AS due_at
FROM public.users u
JOIN public.profiles p ON p.user_id = u.id
LEFT JOIN public.notification_prefs prefs ON prefs.user_id = u.id
CROSS JOIN LATERAL (
  SELECT floor(extract(epoch FROM now() - p.last_active_at) / 86400)::integer AS days_away
) elapsed
CROSS JOIN LATERAL (
  SELECT CASE
    WHEN elapsed.days_away >= 30 THEN (elapsed.days_away / 30) * 30
    WHEN elapsed.days_away >= 14 THEN 14
    WHEN elapsed.days_away >= 7 THEN 7
    ELSE 3
  END AS day_number
) step
WHERE p.last_active_at <= now() - interval '72 hours'
  AND p.visibility = 'visible'
  AND p.onboarding_completed AND p.approved_at <= now()
  AND u.deleted_at IS NULL AND u.deletion_status = 'active'
  AND NOT coalesce(u.is_banned, false) AND NOT coalesce(u.is_shadowbanned, false)
  AND (u.messaging_suspended_until IS NULL OR u.messaging_suspended_until <= now())
  AND coalesce(u.account_role, 'member') <> 'guardian'
  AND coalesce(prefs.inactive_nudge, true)
  AND (step.day_number <> 14 OR (p.completeness_score < 100
       AND cardinality(private.profile_completion_gaps(p)) > 0))
  AND EXISTS (
    SELECT FROM public.photos ph
    WHERE ph.profile_id = p.id AND ph.order_index = 0 AND ph.status = 'active'
      AND ph.admin_approved AND ph.nsfw_cleared
  );

REVOKE ALL ON private.inactivity_reminder_audience FROM PUBLIC, anon, authenticated, service_role;

-- No claims about matches, views or interest. Keep lock-screen titles neutral.
CREATE FUNCTION private.inactivity_reminder_body(p_language text, p_day integer)
RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $copy$
  SELECT CASE p_day WHEN 3 THEN d3 WHEN 7 THEN d7 WHEN 14 THEN d14
                    WHEN 30 THEN d30 WHEN 60 THEN d60 ELSE monthly END
  FROM (VALUES
    ('ar',
      'تصفّح الملفات في «اكتشف» عندما يناسبك الوقت.',
      'راجع فلاتر البحث لتجد الملفات التي تناسبك.',
      'أكمل تفاصيل ملفك ليتمكن الآخرون من التعرّف عليك بشكل أفضل.',
      'هل تحتاج إلى استراحة؟ يمكنك إيقاف ظهور ملفك مؤقتًا من الإعدادات.',
      'هل ما زلت تبحث؟ راجع تفاصيل ملفك وتفضيلاتك.',
      'يمكنك العودة متى شئت أو إيقاف ظهور ملفك مؤقتًا من الإعدادات.'),
    ('bn',
      'সময় হলে ডিসকভারে প্রোফাইলগুলো দেখুন।',
      'আপনার পছন্দ অনুযায়ী প্রোফাইল দেখতে ফিল্টারগুলো দেখে নিন।',
      'অন্যরা যেন আপনাকে আরও ভালোভাবে জানতে পারেন, তাই প্রোফাইলের বাকি তথ্য যোগ করুন।',
      'বিরতি নিতে চান? সেটিংস থেকে প্রোফাইল সাময়িকভাবে আড়াল করতে পারেন।',
      'এখনও খুঁজছেন? প্রোফাইলের তথ্য ও পছন্দগুলো মিলিয়ে নিন।',
      'সুবিধামতো ফিরে আসুন অথবা সেটিংস থেকে প্রোফাইল সাময়িকভাবে আড়াল করুন।'),
    ('de',
      'Schau dir in Ruhe Profile unter „Entdecken“ an.',
      'Prüfe, ob deine Suchfilter noch zu deinen Wünschen passen.',
      'Ergänze dein Profil, damit andere dich besser kennenlernen können.',
      'Brauchst du eine Pause? Du kannst dein Profil in den Einstellungen pausieren.',
      'Noch auf der Suche? Prüfe deine Profilangaben und Wünsche.',
      'Komm zurück, wenn es dir passt, oder pausiere dein Profil in den Einstellungen.'),
    ('en',
      'Browse profiles in Discover when you have a moment.',
      'Check that your Discover filters still match what you’re looking for.',
      'Add a few details to your profile to help others get to know you.',
      'Taking a break? You can pause your profile in Settings.',
      'Still looking? Check that your profile and preferences are up to date.',
      'Come back when you’re ready, or pause your profile in Settings.'),
    ('fr',
      'Parcourez les profils dans Découvrir quand vous avez un moment.',
      'Vérifiez que vos filtres correspondent toujours à vos attentes.',
      'Complétez votre profil pour aider les autres à mieux vous connaître.',
      'Besoin d’une pause ? Vous pouvez suspendre votre profil dans les paramètres.',
      'Toujours en recherche ? Vérifiez vos informations et vos préférences.',
      'Revenez à votre rythme ou suspendez votre profil dans les paramètres.'),
    ('hi',
      'समय मिले तो डिस्कवर में प्रोफ़ाइल देखें।',
      'देखें कि डिस्कवर के फ़िल्टर अब भी आपकी पसंद के मुताबिक हैं या नहीं।',
      'प्रोफ़ाइल में कुछ और जानकारी जोड़ें ताकि दूसरे आपको बेहतर जान सकें।',
      'थोड़ा समय चाहिए? सेटिंग्स में अपनी प्रोफ़ाइल को अस्थायी रूप से छिपा सकते हैं।',
      'अब भी तलाश जारी है? अपनी प्रोफ़ाइल की जानकारी और पसंद एक बार जाँच लें।',
      'जब चाहें वापस आएँ या सेटिंग्स में अपनी प्रोफ़ाइल को अस्थायी रूप से छिपा दें।'),
    ('id',
      'Lihat profil di Jelajahi saat Anda punya waktu.',
      'Periksa apakah filter pencarian masih sesuai dengan keinginan Anda.',
      'Lengkapi profil agar orang lain dapat mengenal Anda lebih baik.',
      'Ingin beristirahat? Anda bisa menjeda profil di Pengaturan.',
      'Masih mencari? Periksa kembali informasi profil dan preferensi Anda.',
      'Kembali saat Anda siap atau jeda profil Anda di Pengaturan.'),
    ('ms',
      'Lihat profil di Teroka apabila ada masa.',
      'Semak sama ada penapis carian masih menepati pilihan anda.',
      'Lengkapkan profil supaya orang lain dapat mengenali anda dengan lebih baik.',
      'Perlukan rehat? Anda boleh menjeda profil dalam Tetapan.',
      'Masih mencari? Semak maklumat profil dan pilihan anda.',
      'Kembali apabila bersedia atau jeda profil anda dalam Tetapan.'),
    ('tr',
      'Vaktiniz olduğunda Keşfet bölümündeki profillere göz atın.',
      'Arama filtrelerinizin hâlâ tercihlerinize uygun olup olmadığını kontrol edin.',
      'Başkalarının sizi daha iyi tanıması için profilinizi tamamlayın.',
      'Ara mı veriyorsunuz? Ayarlardan profilinizi duraklatabilirsiniz.',
      'Hâlâ arıyor musunuz? Profil bilgilerinizi ve tercihlerinizi gözden geçirin.',
      'Hazır olduğunuzda geri dönün veya ayarlardan profilinizi duraklatın.'),
    ('ur',
      'وقت ملے تو ڈسکور میں پروفائلز دیکھیں۔',
      'دیکھیں کہ ڈسکور کے فلٹرز اب بھی آپ کی پسند کے مطابق ہیں یا نہیں۔',
      'اپنی پروفائل میں کچھ مزید معلومات شامل کریں تاکہ دوسرے آپ کو بہتر جان سکیں۔',
      'وقفہ لینا چاہتے ہیں؟ سیٹنگز میں اپنی پروفائل عارضی طور پر چھپا سکتے ہیں۔',
      'کیا آپ کی تلاش جاری ہے؟ اپنی پروفائل کی معلومات اور ترجیحات دیکھ لیں۔',
      'جب چاہیں واپس آئیں یا سیٹنگز میں اپنی پروفائل عارضی طور پر چھپا دیں۔')
  ) AS messages(lang, d3, d7, d14, d30, d60, monthly)
  WHERE lang IN ('en', lower(left(btrim(p_language), 2)))
  ORDER BY (lang = 'en')
  LIMIT 1;
$copy$;

REVOKE ALL ON FUNCTION private.inactivity_reminder_body(text, integer) FROM PUBLIC, anon, authenticated;

-- Keep the existing daily worker, lock, batch limit, quiet-hour queue and
-- Premium boost logic. The due timestamp is relative to the last visit.
CREATE OR REPLACE FUNCTION private.process_member_reminders(
  p_batch_size integer DEFAULT 500
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_limit integer := greatest(1, least(coalesce(p_batch_size, 500), 2000));
  v_member record;
  v_inactive integer := 0;
  v_boost integer := 0;
BEGIN
  IF NOT pg_try_advisory_xact_lock(
    hashtextextended('member_reminders', 220)
  ) THEN
    RETURN jsonb_build_object('busy', true, 'inactive', 0, 'boost', 0);
  END IF;

  FOR v_member IN
    SELECT u.id, u.preferred_language, a.day_number
    FROM private.inactivity_reminder_audience a
    JOIN public.users u ON u.id = a.user_id
    WHERE coalesce(u.last_inactive_nudge_at, '-infinity'::timestamptz) < a.due_at
      AND coalesce(greatest(u.last_nudge_sent_at, u.last_inactive_nudge_at),
                   '-infinity'::timestamptz)
          <= now() - interval '3 days' + interval '1 hour'
      -- A late run near a monthly boundary must not produce a second
      -- monthly reminder a few days later. A real visit resets the cycle.
      AND (a.day_number < 60 OR u.last_inactive_nudge_at IS NULL
           OR u.last_inactive_nudge_at < a.last_active_at
           OR u.last_inactive_nudge_at <= now() - interval '30 days' + interval '1 hour')
    ORDER BY a.due_at, u.id
    FOR UPDATE OF u SKIP LOCKED
    LIMIT v_limit
  LOOP
    UPDATE public.users
    SET last_inactive_nudge_at = now()
    WHERE id = v_member.id;
    PERFORM public.queue_notification(
      v_member.id, 'inactive_nudge', 'Silarah',
      private.inactivity_reminder_body(v_member.preferred_language, v_member.day_number),
      CASE WHEN v_member.day_number = 14 THEN 'silarah://complete-profile'
           WHEN v_member.day_number >= 30 THEN 'silarah://profile'
           ELSE 'silarah://discover' END
    );
    v_inactive := v_inactive + 1;
  END LOOP;

  FOR v_member IN
    SELECT p.id AS profile_id, p.user_id
    FROM public.profiles p
    JOIN public.users u ON u.id = p.user_id
    LEFT JOIN public.notification_prefs prefs ON prefs.user_id = u.id
    WHERE u.deleted_at IS NULL
      AND coalesce(u.is_banned, false) = false
      AND p.visibility = 'visible'
      AND p.boost_last_activated_at IS NOT NULL
      AND p.boost_last_activated_at <= now() - interval '7 days'
      AND (
        p.boost_ready_notified_at IS NULL
        OR p.boost_ready_notified_at < p.boost_last_activated_at
      )
      AND coalesce(prefs.boost_available, true) = true
      AND public.has_active_premium(u.id)
    ORDER BY p.boost_last_activated_at, p.id
    FOR UPDATE OF p SKIP LOCKED
    LIMIT v_limit
  LOOP
    UPDATE public.profiles
    SET boost_ready_notified_at = now()
    WHERE id = v_member.profile_id;
    PERFORM public.queue_notification(
      v_member.user_id,
      'boost_ready',
      'Your weekly boost is ready',
      'Activate it from your profile to receive two hours of priority placement.',
      'silarah://profile'
    );
    v_boost := v_boost + 1;
  END LOOP;

  RETURN jsonb_build_object(
    'busy', false,
    'inactive', v_inactive,
    'boost', v_boost
  );
END;
$$;

REVOKE ALL ON FUNCTION private.process_member_reminders(integer)
  FROM PUBLIC, anon, authenticated;

-- Active-member profile tips and away reminders share a single cooldown.
CREATE OR REPLACE FUNCTION private.profile_nudge_audience(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.users u
    JOIN public.profiles p ON p.user_id = u.id
    LEFT JOIN public.notification_prefs prefs ON prefs.user_id = u.id
    WHERE u.id = p_user_id
      AND u.deleted_at IS NULL
      AND u.deletion_status = 'active'
      AND coalesce(u.is_banned, false) = false
      AND coalesce(u.is_shadowbanned, false) = false
      AND (u.messaging_suspended_until IS NULL
           OR u.messaging_suspended_until <= now())
      AND coalesce(u.account_role, 'member') <> 'guardian'
      AND p.visibility = 'visible'
      AND coalesce(p.onboarding_completed, false) = true
      AND p.approved_at <= now() - interval '1 day'
      AND p.last_active_at > now() - interval '3 days'
      AND coalesce(prefs.inactive_nudge, true) = true
      AND coalesce(greatest(u.last_nudge_sent_at, u.last_inactive_nudge_at),
                   '-infinity'::timestamptz)
          <= now() - interval '3 days' + interval '1 hour'
  );
$$;

-- Expire only undelivered activity reminders. Recheck after resetting
-- expired leases, before handing any messages to the dispatcher. A return,
-- pause, opt-out, loss of the main photo or a later milestone invalidates
-- the queued reminder. An active-member tip should also expire on pause
-- or transition to inactivity. Leave all other types and sent history alone.
DO $migration$
DECLARE
  checkout regprocedure := 'public.checkout_notifications(integer)';
  definition text := replace(pg_get_functiondef(checkout), E'\r\n', E'\n');
  anchor text := '  -- Rows queued before the account was deleted or banned are never pushed.';
BEGIN
  IF strpos(definition, anchor) = 0 THEN
    RAISE EXCEPTION 'Unexpected notification checkout definition';
  END IF;
  EXECUTE replace(definition, anchor, $new$  DELETE FROM public.notifications n
  WHERE n.sent_at IS NULL AND n.delivery_status = 'pending'
    AND (
      (n.type = 'inactive_nudge' AND NOT EXISTS (
        SELECT FROM private.inactivity_reminder_audience a
        WHERE a.user_id = n.user_id AND a.due_at <= n.created_at
      ))
      OR (n.type = 'profile_nudge' AND NOT EXISTS (
        SELECT FROM public.profiles p
        WHERE p.user_id = n.user_id AND p.visibility = 'visible'
          AND p.last_active_at > now() - interval '3 days'
      ))
    );

$new$ || anchor);
END;
$migration$;
