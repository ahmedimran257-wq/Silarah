import '../models/onboarding_data.dart';

/// Jurisdiction-specific starting values for member privacy settings.
///
/// Quebec's Law 25 requires the most private setting by default. The member
/// can still choose a more open option; only the preselected value changes.
abstract final class PrivacyDefaults {
  static bool isQuebec({String? countryCode, String? regionName}) {
    final country = countryCode?.trim().toUpperCase();
    if (country != 'CA' && country != 'CAN') return false;
    final region = (regionName ?? '')
        .trim()
        .toLowerCase()
        .replaceAll('é', 'e');
    return region == 'quebec' || region == 'qc';
  }

  static PhotoPrivacy photoPrivacy({String? countryCode, String? regionName}) =>
      isQuebec(countryCode: countryCode, regionName: regionName)
          ? PhotoPrivacy.requestOnly
          : PhotoPrivacy.publicAll;
}
