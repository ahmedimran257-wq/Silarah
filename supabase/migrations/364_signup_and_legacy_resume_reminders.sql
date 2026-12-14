-- A paused flag is not evidence of an automatic pause. Capture only rows
-- whose last write is provably the old worker's own committed transaction.
-- Do this once, before its ledger rolls off. Never update visibility here.
CREATE TABLE private.member_recovery (
  user_id uuid PRIMARY KEY REFERENCES public.users(id) ON DELETE CASCADE,
  auto_paused_at timestamptz,
  signup_suppressed boolean NOT NULL DEFAULT false,
  progress_at timestamptz,
  signup_milestone smallint NOT NULL DEFAULT 0 CHECK (signup_milestone IN (0, 1, 5)),
  invited_at timestamptz,
  queued_at timestamptz,
  queued_activity timestamptz,
  queued_step integer
);
REVOKE ALL ON private.member_recovery FROM PUBLIC, anon, authenticated, service_role;
ALTER TABLE private.member_recovery ENABLE ROW LEVEL SECURITY;

-- xmin is used only for this contemporaneous comparison, never as a
-- permanent identifier. Even an identical timestamp on its own is unsafe.
CREATE VIEW private.proven_inactivity_pauses AS
SELECT p.user_id, p.updated_at AS paused_at
FROM public.profiles p
JOIN private.job_runs j ON j.started_at = p.updated_at AND j.xmin = p.xmin
WHERE j.job_name = 'hide_inactive_profiles_daily' AND j.status = 'completed'
  AND j.finished_at IS NOT NULL
  AND p.visibility = 'paused' AND p.onboarding_completed
  AND p.approved_at <= j.started_at
  AND (p.last_active_at IS NULL OR p.last_active_at < j.started_at - interval '30 days');
REVOKE ALL ON private.proven_inactivity_pauses FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO private.member_recovery(user_id, auto_paused_at)
SELECT DISTINCT user_id, paused_at FROM private.proven_inactivity_pauses;

-- A new pause (including setting paused again) permanently cancels
-- legacy eligibility. Never treat a pause request as an unfinished draft.
-- Newly created signup drafts have DEFAULT 'paused', not a pause UPDATE.
CREATE FUNCTION private.cancel_member_recovery() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.visibility = 'paused' AND NOT NEW.onboarding_completed THEN
    INSERT INTO private.member_recovery(user_id, signup_suppressed)
    VALUES (NEW.user_id, true)
    ON CONFLICT (user_id) DO UPDATE SET auto_paused_at = NULL, signup_suppressed = true;
  ELSE
    UPDATE private.member_recovery SET auto_paused_at = NULL, signup_suppressed = true
      WHERE user_id = NEW.user_id AND (auto_paused_at IS NOT NULL OR NOT signup_suppressed);
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION private.cancel_member_recovery() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER cancel_member_recovery_on_visibility
AFTER UPDATE OF visibility ON public.profiles
FOR EACH ROW EXECUTE FUNCTION private.cancel_member_recovery();

-- Early signup steps have no profile yet. Restart the waiting period when
-- the member progresses or goes back, without resetting the lifetime cap.
CREATE FUNCTION private.record_signup_progress() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO private.member_recovery(user_id, progress_at)
  VALUES (NEW.id, now())
  ON CONFLICT (user_id) DO UPDATE SET progress_at = now();
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION private.record_signup_progress() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER record_signup_progress
AFTER UPDATE OF onboarding_step ON public.users
FOR EACH ROW WHEN (NEW.onboarding_completed IS FALSE AND
  OLD.onboarding_step IS DISTINCT FROM NEW.onboarding_step)
EXECUTE FUNCTION private.record_signup_progress();

-- Shared by enqueue and checkout. A finished account missing a photo is
-- not a signup draft. A manual pause or ambiguous history never qualifies
-- for a resume invitation. No FCM address means no useful signup push.
CREATE VIEW private.member_recovery_audience AS
SELECT u.id AS user_id, u.preferred_language, u.onboarding_step AS step,
       recent.activity_at,
       CASE WHEN u.onboarding_completed THEN 'resume_invite' ELSE 'signup_reminder' END AS kind,
       CASE WHEN u.onboarding_completed THEN 0
            WHEN recent.activity_at <= now() - interval '120 hours' THEN 5
            ELSE 1 END AS milestone
FROM public.users u
LEFT JOIN public.profiles p ON p.user_id = u.id
LEFT JOIN private.member_recovery r ON r.user_id = u.id
LEFT JOIN public.user_presence presence ON presence.user_id = u.id
LEFT JOIN public.notification_prefs prefs ON prefs.user_id = u.id
CROSS JOIN LATERAL (
  -- A draft edit is progress. The legacy job's own write is not a visit.
  SELECT greatest(u.created_at, p.created_at, p.last_active_at,
                  CASE WHEN NOT u.onboarding_completed THEN p.updated_at END,
                  presence.last_seen_at, r.progress_at) AS activity_at
) recent
WHERE u.deleted_at IS NULL AND u.deletion_status = 'active'
  AND NOT coalesce(u.is_banned, false) AND NOT coalesce(u.is_shadowbanned, false)
  AND (u.messaging_suspended_until IS NULL OR u.messaging_suspended_until <= now())
  AND u.account_role IN ('member', 'member_guardian')
  AND coalesce(prefs.inactive_nudge, true)
  AND recent.activity_at <= now() - interval '24 hours'
  AND (
    (u.onboarding_completed IS FALSE AND u.onboarding_step BETWEEN 0 AND 4
      AND recent.activity_at > now() - interval '14 days'
      AND NOT coalesce(r.signup_suppressed, false) AND r.auto_paused_at IS NULL
      AND (p.id IS NULL OR (p.onboarding_completed IS FALSE AND p.approved_at IS NULL
        AND p.visibility = 'paused' AND NOT EXISTS (
          SELECT FROM public.photos ph WHERE ph.profile_id = p.id
        )))
      AND EXISTS (SELECT FROM public.user_fcm_tokens f WHERE f.user_id = u.id))
    OR
    (u.onboarding_completed AND p.onboarding_completed AND p.visibility = 'paused'
      AND r.auto_paused_at = p.updated_at AND p.approved_at <= r.auto_paused_at
      AND (presence.last_seen_at IS NULL OR presence.last_seen_at <= r.auto_paused_at)
      AND EXISTS (SELECT FROM public.launch_countries c WHERE c.country_code = upper(p.country_code) AND c.enabled)
      AND EXISTS (
        SELECT FROM public.photos ph WHERE ph.profile_id = p.id AND ph.order_index = 0
          AND ph.status = 'active' AND ph.admin_approved AND ph.nsfw_cleared
      ))
  );
REVOKE ALL ON private.member_recovery_audience FROM PUBLIC, anon, authenticated, service_role;

-- Neutral lock-screen title, no names, sensitive fields or claims about
-- matches. FCM and the inbox both use an existing 50700 deep link.
CREATE FUNCTION private.recovery_message(p_language text, p_kind text, p_step integer, p_day integer)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT CASE WHEN p_kind = 'resume_invite' THEN resume_copy
              WHEN p_day = 5 THEN final_copy
              WHEN p_step = 4 THEN photo_copy
              ELSE draft_copy END
  FROM (VALUES
    ('en', 'Continue your signup from where you left off.',
     'Add a main photo and choose who can see it to finish signing up.',
     'Your signup is saved. You can finish whenever you’re ready.',
     'The old inactivity rule paused your profile. Open Profile and choose Resume if you want to be visible again.'),
    ('hi', 'जहाँ आपने पंजीकरण छोड़ा था, वहीं से आगे बढ़ें।',
     'पंजीकरण पूरा करने के लिए मुख्य फ़ोटो जोड़ें और चुनें कि उसे कौन देख सकता है।',
     'आपकी जानकारी सहेजी गई है। जब चाहें पंजीकरण पूरा करें।',
     'निष्क्रियता के पुराने नियम से आपकी प्रोफ़ाइल रोक दी गई थी। फिर से दिखने के लिए प्रोफ़ाइल खोलें और दोबारा शुरू करने का विकल्प चुनें।'),
    ('ur', 'جہاں آپ نے رجسٹریشن چھوڑی تھی وہیں سے جاری رکھیں۔',
     'رجسٹریشن مکمل کرنے کے لیے مرکزی تصویر شامل کریں اور منتخب کریں کہ اسے کون دیکھ سکتا ہے۔',
     'آپ کی معلومات محفوظ ہیں۔ جب چاہیں رجسٹریشن مکمل کریں۔',
     'غیر فعالیت کے پرانے اصول کے تحت آپ کی پروفائل روک دی گئی تھی۔ دوبارہ نظر آنے کے لیے پروفائل کھولیں اور اسے بحال کرنے کا اختیار منتخب کریں۔'),
    ('ar', 'تابع التسجيل من حيث توقفت.',
     'أضف صورة رئيسية وحدد من يمكنه رؤيتها لإكمال التسجيل.',
     'حفظنا تقدمك في التسجيل. أكمله متى شئت.',
     'أُوقف ظهور ملفك وفقًا لقاعدة عدم النشاط السابقة. للظهور مجددًا، افتح ملفك واختر استئناف الظهور.'),
    ('bn', 'যেখানে থেমেছিলেন সেখান থেকে নিবন্ধন চালিয়ে যান।',
     'নিবন্ধন শেষ করতে একটি প্রধান ছবি যোগ করুন এবং কারা এটি দেখতে পাবেন তা ঠিক করুন।',
     'আপনার তথ্য সংরক্ষিত আছে। সুবিধামতো নিবন্ধন শেষ করুন।',
     'নিষ্ক্রিয়তার আগের নিয়মে আপনার প্রোফাইল সাময়িকভাবে বন্ধ হয়েছিল। আবার দেখা দিতে চাইলে প্রোফাইল খুলে পুনরায় চালুর বিকল্প বেছে নিন।'),
    ('de', 'Setze deine Anmeldung dort fort, wo du aufgehört hast.',
     'Füge ein Hauptfoto hinzu und wähle aus, wer es sehen darf, um deine Anmeldung abzuschließen.',
     'Dein Fortschritt ist gespeichert. Schließe die Anmeldung ab, wenn du bereit bist.',
     'Die frühere Inaktivitätsregel hat dein Profil pausiert. Wenn du wieder sichtbar sein möchtest, öffne dein Profil und wähle „Fortsetzen“.'),
    ('fr', 'Reprenez votre inscription là où vous en étiez.',
     'Ajoutez une photo principale et choisissez qui peut la voir pour terminer votre inscription.',
     'Votre progression est enregistrée. Terminez votre inscription quand vous le souhaitez.',
     'Votre profil a été mis en pause par l’ancienne règle d’inactivité. Pour redevenir visible, ouvrez votre profil et choisissez de le réactiver.'),
    ('id', 'Lanjutkan pendaftaran dari langkah terakhir Anda.',
     'Tambahkan foto utama dan pilih siapa yang bisa melihatnya untuk menyelesaikan pendaftaran.',
     'Progres Anda tersimpan. Selesaikan pendaftaran saat Anda siap.',
     'Aturan lama tentang ketidakaktifan menjeda profil Anda. Jika ingin terlihat lagi, buka profil dan pilih untuk mengaktifkannya kembali.'),
    ('ms', 'Teruskan pendaftaran dari langkah terakhir anda.',
     'Tambah foto utama dan pilih siapa yang boleh melihatnya untuk melengkapkan pendaftaran.',
     'Kemajuan anda telah disimpan. Lengkapkan pendaftaran apabila anda bersedia.',
     'Peraturan lama tentang ketidakaktifan menjeda profil anda. Jika mahu dilihat semula, buka profil dan pilih untuk mengaktifkannya semula.'),
    ('tr', 'Kaydınıza kaldığınız yerden devam edin.',
     'Kaydınızı tamamlamak için bir ana fotoğraf ekleyin ve kimlerin görebileceğini seçin.',
     'Bilgileriniz kaydedildi. Hazır olduğunuzda kaydınızı tamamlayabilirsiniz.',
     'Eski hareketsizlik kuralı nedeniyle profiliniz duraklatıldı. Tekrar görünmek isterseniz profilinizi açıp devam etmeyi seçin.')
  ) AS messages(lang, draft_copy, photo_copy, final_copy, resume_copy)
  WHERE lang IN ('en', lower(left(btrim(p_language), 2)))
  ORDER BY (lang = 'en') LIMIT 1;
$$;
REVOKE ALL ON FUNCTION private.recovery_message(text, text, integer, integer)
  FROM PUBLIC, anon, authenticated, service_role;

-- Called under the existing daily worker's transaction lock. Never catch
-- up missed milestones. A member can receive at most two signup reminders
-- over the account lifetime and at most one legacy invitation.
CREATE FUNCTION private.queue_member_recovery(p_limit integer)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  recipient record;
  queued integer := 0;
BEGIN
  FOR recipient IN
    SELECT a.*
    FROM private.member_recovery_audience a
    JOIN public.users u ON u.id = a.user_id
    LEFT JOIN private.member_recovery r ON r.user_id = a.user_id
    WHERE ((a.kind = 'signup_reminder' AND coalesce(r.signup_milestone, 0) < a.milestone)
       OR (a.kind = 'resume_invite' AND r.invited_at IS NULL))
      AND coalesce(greatest(u.last_nudge_sent_at, u.last_inactive_nudge_at, r.queued_at),
                   '-infinity'::timestamptz) <= now() - interval '72 hours'
    ORDER BY a.activity_at, a.user_id
    LIMIT least(greatest(p_limit, 1), 2000)
    FOR UPDATE OF u SKIP LOCKED
  LOOP
    INSERT INTO private.member_recovery AS r
      (user_id, signup_milestone, invited_at, queued_at, queued_activity, queued_step)
    VALUES (recipient.user_id, recipient.milestone,
      CASE WHEN recipient.kind = 'resume_invite' THEN now() END,
      now(), recipient.activity_at, recipient.step)
    ON CONFLICT (user_id) DO UPDATE SET
      signup_milestone = greatest(r.signup_milestone, excluded.signup_milestone),
      invited_at = coalesce(r.invited_at, excluded.invited_at),
      queued_at = now(), queued_activity = excluded.queued_activity, queued_step = excluded.queued_step
    WHERE (recipient.kind = 'resume_invite' AND r.invited_at IS NULL AND r.auto_paused_at IS NOT NULL)
       OR (recipient.kind = 'signup_reminder' AND NOT r.signup_suppressed
           AND r.signup_milestone < excluded.signup_milestone);
    IF NOT FOUND THEN CONTINUE; END IF;

    UPDATE public.users SET last_inactive_nudge_at = now() WHERE id = recipient.user_id;
    PERFORM public.queue_notification(recipient.user_id, recipient.kind, 'Silarah',
      private.recovery_message(recipient.preferred_language, recipient.kind, recipient.step, recipient.milestone),
      'silarah://profile');
    queued := queued + 1;
  END LOOP;
  RETURN queued;
END;
$$;
REVOKE ALL ON FUNCTION private.queue_member_recovery(integer) FROM PUBLIC, anon, authenticated, service_role;

-- Preserve the installed dispatcher's lease recovery, token checks, limits,
-- quiet hours and type preferences. Abort if any expected hook has moved.
DO $migration$
DECLARE
  worker regprocedure := 'private.process_member_reminders(integer)';
  prefs regprocedure := 'public.notification_push_enabled(uuid,text)';
  checkout regprocedure := 'public.checkout_notifications(integer)';
  definition text;
  anchor text;
BEGIN
  definition := pg_get_functiondef(worker);
  anchor := $old$'boost', v_boost$old$;
  IF array_length(string_to_array(definition, anchor), 1) <> 2 THEN
    RAISE EXCEPTION 'Unexpected member reminder worker';
  END IF;
  EXECUTE replace(definition, anchor,
    anchor || $new$, 'recovery', private.queue_member_recovery(v_limit)$new$);

  definition := pg_get_functiondef(prefs);
  anchor := $old$'inactive_nudge', 'profile_nudge'$old$;
  IF array_length(string_to_array(definition, anchor), 1) <> 2 THEN
    RAISE EXCEPTION 'Unexpected reminder preference mapping';
  END IF;
  EXECUTE replace(definition, anchor, anchor || $new$, 'signup_reminder', 'resume_invite'$new$);

  definition := pg_get_functiondef(checkout);
  anchor := '  -- Rows queued before the account was deleted or banned are never pushed.';
  IF array_length(string_to_array(definition, anchor), 1) <> 2 THEN
    RAISE EXCEPTION 'Unexpected notification checkout';
  END IF;
  EXECUTE replace(definition, anchor, $new$  -- Revalidate after quiet hours or an expired delivery lease. Changes
  -- to signup progress, visibility, activity or consent invalidate the push.
  DELETE FROM public.notifications n
  WHERE n.sent_at IS NULL AND n.delivery_status = 'pending'
    AND n.type IN ('signup_reminder', 'resume_invite')
    AND NOT EXISTS (
      SELECT FROM private.member_recovery_audience a
      JOIN private.member_recovery r ON r.user_id = a.user_id
      WHERE a.user_id = n.user_id AND a.kind = n.type
        AND r.queued_at = n.created_at AND r.queued_activity = a.activity_at
        AND r.queued_step IS NOT DISTINCT FROM a.step
        AND n.created_at > now() - interval '24 hours'
        AND ((a.kind = 'signup_reminder' AND r.signup_milestone = a.milestone)
             OR (a.kind = 'resume_invite' AND r.invited_at = n.created_at))
    );

$new$ || anchor);
END;
$migration$;
