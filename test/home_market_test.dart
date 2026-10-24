import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/discovery/discovery_filter.dart';
import 'package:silarah/core/data/home_market.dart';
import 'package:silarah/l10n/ui_copy.dart';

void main() {
  test('every launch market maps its whole-country scope to same_country', () {
    for (final code in ['IN', 'US', 'CA']) {
      final market = HomeMarket.forCountry(code)!;
      final filter = DiscoveryFilter(distanceLabel: market.scopeValue);
      expect(filter.locationScope, 'same_country', reason: code);
      expect(market.isScopeSelected(market.scopeValue), isTrue);
    }
    expect(HomeMarket.forCountry('GB'), isNull);
    expect(HomeMarket.india.isScopeSelected('Anywhere in India'), isTrue);
  });

  test('US and Canada market copy is translated in every UI locale', () {
    const locales = ['ar', 'bn', 'de', 'fr', 'hi', 'id', 'ms', 'tr', 'ur'];
    for (final market in [HomeMarket.unitedStates, HomeMarket.canada]) {
      for (final copy in [
        market.scopeLabel,
        market.scopeSemantics,
        market.scopeDescription,
        market.locationSection,
        market.regionHint,
        market.cityHint,
      ]) {
        for (final locale in locales) {
          expect(UiCopy.hasTranslation(locale, copy), isTrue,
              reason: '$locale: $copy');
        }
      }
    }
  });

  test('filter sheet searches the viewer market instead of India only', () {
    final sheet = File('lib/features/home/widgets/discovery_filter_sheet.dart')
        .readAsStringSync();
    expect(sheet, contains('countryCode: market.countryCode'));
    expect(sheet, isNot(contains("countryCode: 'IN'")));
    expect(sheet, contains('HomeMarket.forCountry(viewerCountry)'));
  });
}
