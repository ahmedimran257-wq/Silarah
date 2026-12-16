import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// App fixes from the third audit (19 Nov 2026). Each guards a scenario that
// hurt real members: shared phones, flaky networks, failed blocks.
void main() {
  String read(String path) => File(path).readAsStringSync();

  test('the next account on a phone never inherits the previous one', () {
    final main = read('lib/main.dart');
    expect(main, contains('_onboardingCubit.reset();'));
    expect(main, contains("prefs.remove('user_country_code')"));
    expect(
        main, contains('prefs.remove(WaliModeService.pendingInvitationKey)'));
    // Every sign-out, including remote ones, retires the push token. Since
    // voice calls (spec 9 gate 7) the account is first forgotten for ringing;
    // whenComplete retires the token whatever that step does.
    expect(main, contains('.whenComplete(FcmService.instance.onUserLogout)'));
    final auth = read('lib/core/cubits/auth/auth_cubit.dart');
    expect(auth, contains('_syncDeviceCountry(authData)'));
    final fcm = read('lib/core/services/fcm_service.dart');
    expect(fcm, contains('await _messaging.deleteToken();'));
    final reminder = read('lib/core/services/policy_reminder_service.dart');
    expect(reminder,
        contains(r"${SupabaseService.currentUserId ?? 'signed_out'}"));
  });

  test('a failed profile read can never be saved over the real profile', () {
    final writer = read('lib/core/services/profile_write_service.dart');
    expect(writer, contains('throw ProfileLoadException(error);'));
    final cubit = read('lib/core/cubits/onboarding/onboarding_cubit.dart');
    expect(cubit, contains('on ProfileLoadException catch'));
    expect(cubit, contains('if (!_profileLoaded) {'));
    expect(cubit, contains('void reset() {'));
  });

  test('chat block and report say what really happened', () {
    final cubit = read('lib/core/cubits/chat/chat_cubit.dart');
    expect(cubit, contains('Future<String?> reportMessage('));
    expect(cubit, contains('receipt is String && receipt.isNotEmpty'));
    expect(cubit, contains('Future<bool> blockUser('));
    final screen = read('lib/features/home/screens/chat_screen.dart');
    expect(screen,
        contains("'We could not block this member. Please try again.'"));
    expect(
        screen, contains("'We could not send this report. Please try again.'"));
    expect(screen, contains('receipt == null'));
    expect(screen, contains("context.uiCopy('Report reference')"));
    expect(screen, contains('_conversationMissing'));
    expect(screen, contains('maxLength: 2000,'));
  });

  test('smaller fixes stay in place', () {
    expect(read('lib/core/cubits/subscription/subscription_cubit.dart'),
        contains('SubscriptionService.instance.retryPricing()'));
    expect(read('lib/features/home/screens/interests_screen.dart'),
        contains('bool _isResponding(String interestId)'));
    expect(read('lib/core/widgets/cards/silarah_profile_card.dart'),
        contains("label == context.uiCopy('Online now')"));
    expect(read('lib/features/onboarding/screens/photo_upload_screen.dart'),
        contains('AppColors.readableOn(background)'));
    expect(read('lib/features/onboarding/screens/basic_identity_screen.dart'),
        contains('DateTime.now().toUtc()'));
    final edit = read('lib/features/home/screens/edit_profile_screen.dart');
    expect(edit, contains('ContentFilter.validate(text)'));
    expect(edit, contains('maxLength: 40,'));
  });

  test('server functions limit abuse', () {
    final location = read('supabase/functions/location-search/index.ts');
    expect(location, contains('"location_search_daily"'));
    expect(location, contains('"location_resolve"'));
    expect(location, contains('account_unavailable'));
    expect(read('supabase/functions/validate-photo-upload/index.ts'),
        contains('account_unavailable'));
    expect(read('supabase/functions/get-signed-url/index.ts'),
        contains('.gte("created_at", since)'));
  });

  test('database fixes 312 and 313 keep their key rules', () {
    final m312 = read(
        'supabase/migrations/312_account_export_storage_payment_fixes.sql');
    expect(m312, contains('content_withheld'));
    expect(m312, contains('date_of_birth_locked'));
    expect(m312, contains('city_country_mismatch'));
    expect(m312, contains('enforcement_tombstones'));
    expect(m312, contains("interval '2 hours 5 minutes'"));
    final m313 =
        read('supabase/migrations/313_chat_moderation_integrity_fixes.sql');
    // Phones are 10-13 digit runs; commas never join a run, so salaries in
    // the Indian format and date ranges are not struck.
    expect(m313, contains('v_digit_count BETWEEN 10 AND 13'));
    expect(m313, isNot(contains('[[:space:]/_,.')));
    expect(m313, contains('REVOKE'));
  });

  test('a plan change retires the old plan so refunds end Premium', () {
    final m314 =
        read('supabase/migrations/314_plan_change_replaces_old_plan.sql');
    expect(m314, contains('p_replaced_product_id text DEFAULT NULL'));
    expect(m314, contains("'PRODUCT_REPLACED'"));
    expect(m314,
        contains("NOT IN ('EXPIRATION', 'REVOCATION', 'PRODUCT_REPLACED')"));
    expect(m314, contains('FROM PUBLIC, anon, authenticated;'));
    final webhook = read('supabase/functions/revenuecat-webhook/index.ts');
    expect(webhook, contains('p_replaced_product_id'));
    expect(webhook, contains('new_product_id'));
  });

  test('sign-up codes go only to addresses that accepted the terms', () {
    final m315 = read(
        'supabase/migrations/315_signup_requires_consent_or_staff_invite.sql');
    expect(m315, contains('private.staff_invite_allowlist'));
    expect(m315, contains('admin_prepare_staff_invite'));
    final m317 = read(
        'supabase/migrations/317_prepared_signup_skips_disposable_check.sql');
    // The live hook: consent bound to this exact address, or a prepared one.
    expect(m317, contains('c.bound_email_hash = v_hash'));
    expect(m317, contains('AND c.consumed_at IS NULL'));
    expect(
        m317, contains('NOT v_prepared AND public.is_disposable_email_domain'));
    // Bans apply to every path, prepared or not.
    expect(m317, contains('private.enforcement_tombstones'));
    expect(m317, contains("'http_code', 503"));
    final m316 = read(
        'supabase/migrations/316_signup_allowlist_for_service_fixtures.sql');
    expect(m316, contains("auth.role() IS DISTINCT FROM 'service_role'"));
    expect(m316, contains('FROM PUBLIC, anon;'));
    // The app binds consent before asking for a sign-up code.
    final auth = read('lib/core/cubits/auth/auth_cubit.dart');
    expect(
      auth.indexOf('bindPendingTransactionToEmail(normalizedEmail)'),
      lessThan(auth.indexOf('auth.signInWithOtp(')),
    );
    // Staff invitations prepare the address first (since 9dac418 the staff
    // account is created with the admin API, then emailed a link).
    final staff = read('admin/src/app/(staff)/actions.ts');
    final prepare = staff.indexOf('run("admin_prepare_staff_invite"');
    expect(prepare, greaterThan(-1));
    expect(prepare, lessThan(staff.indexOf('auth.admin.createUser(')));
  });

  test('a blocked chat message explains itself', () {
    expect(read('lib/core/cubits/chat/chat_cubit.dart'),
        contains('bool takeSafetyBlock()'));
    expect(read('lib/features/home/screens/chat_screen.dart'),
        contains('_showContactDetailsRefused'));
    expect(read('lib/features/home/screens/settings_screen.dart'),
        contains('You can create another in 24 hours.'));
  });
}
