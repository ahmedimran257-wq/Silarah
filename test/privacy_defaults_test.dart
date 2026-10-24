import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/legal/privacy_defaults.dart';
import 'package:silarah/core/models/onboarding_data.dart';

void main() {
  test('Quebec members start with request-only photo privacy', () {
    for (final region in ['Quebec', 'Québec', 'QC', ' quebec ']) {
      expect(
        PrivacyDefaults.photoPrivacy(countryCode: 'CA', regionName: region),
        PhotoPrivacy.requestOnly,
        reason: region,
      );
    }
  });

  test('other markets keep the existing open default', () {
    expect(PrivacyDefaults.photoPrivacy(countryCode: 'CA', regionName: 'Ontario'),
        PhotoPrivacy.publicAll);
    expect(PrivacyDefaults.photoPrivacy(countryCode: 'US', regionName: 'Quebec'),
        PhotoPrivacy.publicAll);
    expect(PrivacyDefaults.photoPrivacy(countryCode: 'IN', regionName: null),
        PhotoPrivacy.publicAll);
  });
}
