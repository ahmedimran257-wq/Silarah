import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/discovery/discovery_filter.dart';

void main() {
  test('nationwide starts free and a location selection survives a downgrade',
      () {
    expect(DiscoveryFilter.empty.isAcrossIndia, isTrue);
    expect(DiscoveryFilter.empty.isActive, isFalse);
    for (final label in ['Same City', 'Same State / Region', 'All India']) {
      expect(DiscoveryFilter(distanceLabel: label).requiresPremium, isFalse);
    }
    const fixedCity = DiscoveryFilter(
      stateName: 'Andhra Pradesh',
      cityId: '323',
      cityName: 'Kurnool',
      ageMin: 25,
      trustFilter: 'photo',
    );
    expect(fixedCity.requiresPremium, isTrue);
    final free = fixedCity.withoutPremiumFilters();
    expect(free.cityId, '323');
    expect(free.stateName, 'Andhra Pradesh');
    expect(free.isAcrossIndia, isFalse);
    expect(free.requiresPremium, isFalse);
    final nationwide = free.acrossIndia();
    expect(nationwide.isAcrossIndia, isTrue);
    expect(nationwide.ageMin, 25);
    expect(nationwide.cityName, isNull);
    for (final paid in [
      const DiscoveryFilter(maxDistanceKm: 25),
      const DiscoveryFilter(diasporaMode: true),
      const DiscoveryFilter(browseCountries: ['IN'])
    ]) {
      expect(paid.requiresPremium, isTrue);
      expect(paid.withoutPremiumFilters().isAcrossIndia, isTrue);
    }
  });

  test('explicit maxDistanceKm is the canonical radius', () {
    const filter = DiscoveryFilter(
      maxDistanceKm: 75,
      distanceLabel: '50km',
    );

    expect(filter.effectiveMaxDistanceKm, 75);
    expect(filter.activeCount, 1);
  });

  test('legacy distance labels remain wired', () {
    const filter = DiscoveryFilter(distanceLabel: '100km');

    expect(filter.effectiveMaxDistanceKm, 100);
    expect(filter.activeCount, 1);
  });

  test('non-radius location choices do not create a radius', () {
    const filter = DiscoveryFilter(distanceLabel: 'Same City');

    expect(filter.effectiveMaxDistanceKm, isNull);
    expect(filter.activeCount, 1);
  });

  test('location scopes are mutually deterministic', () {
    expect(
      const DiscoveryFilter(distanceLabel: 'Same City').locationScope,
      'same_city',
    );
    expect(
      const DiscoveryFilter(distanceLabel: 'Same State / Region').locationScope,
      'same_region',
    );
    expect(
      const DiscoveryFilter(distanceLabel: 'Same Country').locationScope,
      'same_country',
    );
    expect(
      const DiscoveryFilter(distanceLabel: 'All India').locationScope,
      'same_country',
    );
    expect(
      const DiscoveryFilter(distanceLabel: 'Anywhere in India').locationScope,
      'same_country',
      reason: 'Saved filters from older builds must migrate safely.',
    );
    expect(
      const DiscoveryFilter(maxDistanceKm: 100).locationScope,
      'radius',
    );
    expect(
      const DiscoveryFilter(browseCountries: ['GB', 'CA']).locationScope,
      'countries',
    );
    expect(
      const DiscoveryFilter(
        diasporaMode: true,
        diasporaCountries: ['PK'],
        browseCountries: ['GB'],
      ).locationScope,
      'diaspora',
    );
  });
}
