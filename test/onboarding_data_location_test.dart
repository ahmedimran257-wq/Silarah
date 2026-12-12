import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/models/onboarding_data.dart';

void main() {
  test('restores complete directory names and reads old city and state drafts',
      () {
    const village = 'Mana (Joshimath, Chamoli)';
    const expected = (city: village, state: 'Uttarakhand');
    expect(
        const OnboardingData(cityName: village, stateName: 'Uttarakhand')
            .savedLocality,
        expected);
    expect(
        const OnboardingData(cityName: '$village, Uttarakhand, India')
            .savedLocality,
        expected);
    expect(const OnboardingData(cityName: village).savedLocality,
        (city: village, state: null));
    expect(
        const OnboardingData(cityName: 'Kurnool, Andhra Pradesh').savedLocality,
        (city: 'Kurnool', state: 'Andhra Pradesh'));
  });

  test('persists stateName separately from cityName', () {
    const data = OnboardingData(
      countryCode: 'IN',
      stateName: 'Andhra Pradesh',
      cityName: 'Kurnool, Andhra Pradesh',
    );

    final restored = OnboardingData.fromJson(data.toJson());

    expect(restored.countryCode, 'IN');
    expect(restored.stateName, 'Andhra Pradesh');
    expect(restored.cityName, 'Kurnool, Andhra Pradesh');
  });
}
