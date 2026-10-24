// SILARAH — Home-market discovery wording
//
// The Premium "whole country" scope and the state/city search follow the
// viewer's own launch market. English strings are UI-copy source keys; their
// translations live in `lib/l10n/` catalogs.

class HomeMarket {
  const HomeMarket._({
    required this.countryCode,
    required this.scopeValue,
    required this.scopeLabel,
    required this.scopeSemantics,
    required this.scopeDescription,
    required this.locationSection,
    required this.regionHint,
    required this.cityHint,
  });

  final String countryCode;

  /// Saved `distanceLabel`; every value maps to the `same_country` scope.
  final String scopeValue;
  final String scopeLabel;
  final String scopeSemantics;
  final String scopeDescription;
  final String locationSection;
  final String regionHint;
  final String cityHint;

  static const india = HomeMarket._(
    countryCode: 'IN',
    scopeValue: 'All India',
    scopeLabel: 'All India',
    scopeSemantics: 'View all profiles from India',
    scopeDescription:
        'Browse eligible profiles across every Indian state and Union Territory. Safety, gender, block and visibility rules still apply.',
    locationSection: 'LOCATION IN INDIA',
    regionHint: 'Search any Indian state or UT',
    cityHint: 'Search any Indian city',
  );

  static const unitedStates = HomeMarket._(
    countryCode: 'US',
    scopeValue: 'Same Country',
    scopeLabel: 'All United States',
    scopeSemantics: 'View all profiles from the United States',
    scopeDescription:
        'Browse eligible profiles across every US state and Washington, DC. Safety, gender, block and visibility rules still apply.',
    locationSection: 'LOCATION IN THE UNITED STATES',
    regionHint: 'Search any US state',
    cityHint: 'Search any US city',
  );

  static const canada = HomeMarket._(
    countryCode: 'CA',
    scopeValue: 'Same Country',
    scopeLabel: 'All Canada',
    scopeSemantics: 'View all profiles from Canada',
    scopeDescription:
        'Browse eligible profiles across every Canadian province and territory. Safety, gender, block and visibility rules still apply.',
    locationSection: 'LOCATION IN CANADA',
    regionHint: 'Search any Canadian province or territory',
    cityHint: 'Search any Canadian city',
  );

  static HomeMarket? forCountry(String? countryCode) =>
      switch (countryCode?.trim().toUpperCase()) {
        'IN' || 'IND' => india,
        'US' || 'USA' => unitedStates,
        'CA' || 'CAN' => canada,
        _ => null,
      };

  bool isScopeSelected(String? distanceLabel) =>
      distanceLabel == scopeValue ||
      (countryCode == 'IN' && distanceLabel == 'Anywhere in India');
}
