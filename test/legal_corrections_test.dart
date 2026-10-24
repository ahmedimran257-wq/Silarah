import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/l10n/ui_copy.dart';

void main() {
  String source(String path) => File(path).readAsStringSync();

  test('device location is coarsened before it leaves the phone and on save', () {
    final service = source('lib/core/services/location_service.dart');
    expect(service, contains("'p_latitude': _approximate(position.latitude)"));
    expect(service, contains("'p_longitude': _approximate(position.longitude)"));
    expect(service, contains('(degrees / 0.02).round() * 0.02'));
    final migration =
        source('supabase/migrations/272_approximate_discovery_location.sql');
    expect(migration, contains('round(p_latitude::numeric / 0.02) * 0.02'));
    expect(migration, contains("WHERE location_source = 'device_coarse'"));
  });

  test('Canadian devices see contract documents in French first', () {
    final gate =
        source('lib/features/onboarding/screens/legal_gate_screen.dart');
    expect(gate, contains("locale.countryCode == 'CA'"));
    expect(gate, contains('preferFrench: _frenchFirst ? true : null'));
    expect(gate, contains('votre volonté expresse'));
    expect(source('lib/features/home/screens/legal_doc_screen.dart'),
        contains('widget.preferFrench'));
  });

  test('background screening is disclosed at signup and on the homepage', () {
    const disclosure =
        'Silarah does not conduct criminal background screenings of its members.';
    expect(source('lib/features/onboarding/screens/legal_gate_screen.dart'),
        contains(disclosure));
    expect(source('site/index.html'), contains(disclosure));
    for (final locale in ['ar', 'bn', 'de', 'fr', 'hi', 'id', 'ms', 'tr', 'ur']) {
      expect(UiCopy.hasTranslation(locale, disclosure), isTrue, reason: locale);
    }
  });

  test('CASL consent request names the sender and the right to withdraw', () {
    final settings = source('lib/features/home/screens/settings_screen.dart');
    expect(settings, contains('from Silarah (support@silarah.com)'));
    expect(settings, contains('You can turn this off at any time'));
  });
}
