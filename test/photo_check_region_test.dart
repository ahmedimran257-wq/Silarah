import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/l10n/ui_copy.dart';

void main() {
  String source(String path) => File(path).readAsStringSync();

  test('server restricts the photo check in IL, TX and WA', () {
    final migration =
        source('supabase/migrations/268_photo_check_state_restrictions.sql');
    expect(migration, contains("IN ('illinois', 'texas', 'washington')"));
    expect(migration, contains('region_restricted boolean'));
    expect(migration, contains("RAISE EXCEPTION ''photo_check_region_unavailable''"));
    expect(migration, contains('AND NOT v_restricted'));
  });

  test('app stops before opening the camera in a restricted state', () {
    final screen = source(
      'lib/features/verification/screens/badge_verification_screen.dart',
    );
    final start = screen.indexOf('Future<void> _start()');
    final restricted = screen.indexOf('status.regionRestricted', start);
    final camera = screen.indexOf('await _initializeCamera()', start);
    expect(restricted, greaterThan(start));
    expect(restricted, lessThan(camera));
    expect(screen, contains('_ScreenState.unavailable => _unavailableView()'));
    expect(
      source('lib/core/services/photo_verification_service.dart'),
      contains("row['region_restricted']"),
    );
  });

  test('restriction copy is translated in every UI locale', () {
    const copy = [
      'Photo check unavailable in your state',
      'The photo trust check is not offered to members in Illinois, Texas or Washington. Your profile and matches are not affected.',
    ];
    for (final locale in ['ar', 'bn', 'de', 'fr', 'hi', 'id', 'ms', 'tr', 'ur']) {
      for (final text in copy) {
        expect(UiCopy.hasTranslation(locale, text), isTrue,
            reason: '$locale: $text');
      }
    }
  });
}
