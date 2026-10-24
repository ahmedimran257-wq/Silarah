import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/notification_prefs/notification_prefs_state.dart';
import 'package:silarah/l10n/ui_copy.dart';

void main() {
  test('undecided Canadian members are opted out of promotions', () {
    const canada = NotificationPrefsState(promotionalDefault: false);
    expect(canada.promotionalEnabled, isFalse);
    expect(canada.copyWith(promotionalMessages: true).promotionalEnabled,
        isTrue);
    const india = NotificationPrefsState();
    expect(india.promotionalEnabled, isTrue);
    expect(india.copyWith(promotionalMessages: false).promotionalEnabled,
        isFalse);
  });

  test('staff campaigns only reach members with promotional consent', () {
    final migration = File(
      'supabase/migrations/269_promotional_message_consent.sql',
    ).readAsStringSync();
    expect(migration, contains("NOT IN ('CA', 'CAN')"));
    expect(migration, contains('AND private.has_promotional_consent(u.id)'));
    final cubit = File(
      'lib/core/cubits/notification_prefs/notification_prefs_cubit.dart',
    ).readAsStringSync();
    expect(cubit, contains("'promotional_messages': snapshot.promotionalMessages"));
  });

  test('settings copy is translated in every UI locale', () {
    for (final locale in ['ar', 'bn', 'de', 'fr', 'hi', 'id', 'ms', 'tr', 'ur']) {
      for (final text in [
        'Offers and announcements',
        'Occasional news and offers from Silarah (support@silarah.com). You can turn this off at any time; account and safety notices are always sent.',
      ]) {
        expect(UiCopy.hasTranslation(locale, text), isTrue,
            reason: '$locale: $text');
      }
    }
  });
}
