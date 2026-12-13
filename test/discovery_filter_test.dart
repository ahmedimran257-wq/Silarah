import 'package:silarah/core/services/filter_preset_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/discovery/discovery_filter.dart';

void main() {
  test('free searches retain every preference when geography changes', () {
    expect(DiscoveryFilter.empty.isAcrossIndia, isTrue);
    expect(DiscoveryFilter.empty.isActive, isFalse);
    const search = DiscoveryFilter(
      ageMin: 25,
      stateName: 'Andhra Pradesh',
      cityId: '323',
      cityName: 'Kurnool',
      trustFilter: 'photo',
      motherTongue: 'Urdu',
      community: 'Ansari',
      livingExpectation: 'separate',
      activeDays: 14,
      joinedDays: 7,
      marriageTimeline: '6_months',
      willingToRelocate: 'open_to_discussion',
    );
    final saved = const FilterPreset(name: 'Local', filter: search).toJson();
    final loaded = FilterPreset.fromJson(saved);
    expect(loaded.toJson(), saved);
    expect(loaded.filter.activeCount, 10);
    final nationwide = loaded.filter.acrossIndia();
    expect(nationwide.isAcrossIndia, isTrue);
    expect(nationwide.cityName, isNull);
    expect(nationwide.ageMin, 25);
    expect(nationwide.trustFilter, 'photo');
    expect(nationwide.activeCount, 9);
    final cleared = nationwide.copyWith(
        clearJoinedDays: true,
        clearActiveDays: true,
        clearMarriageTimeline: true,
        clearWillingToRelocate: true);
    expect(cleared.activeCount, 5);
    expect(cleared.joinedDays, isNull);
    expect(cleared.activeDays, isNull);
    expect(cleared.willingToRelocate, isNull);
    expect(cleared.marriageTimeline, isNull);
  });
  test('old active searches keep their original window', () {
    final old = FilterPreset.fromJson(
        {'activeRecentlyOnly': true, 'distanceLabel': '25km'});
    expect(old.filter.activeDays, 14);
    expect(old.filter.effectiveMaxDistanceKm, 25);
    expect(FilterPreset.fromJson({'activeRecentlyOnly': false}).filter.isActive,
        isFalse);
    expect(
        FilterPreset.fromJson({'joinedDays': 14, 'activeDays': 400})
            .filter
            .isActive,
        isFalse);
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
