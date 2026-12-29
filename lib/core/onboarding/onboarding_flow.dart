import '../models/onboarding_data.dart';

/// The versioned onboarding layout. Keep step numbers in one place so the
/// router, persistence layer, and legacy migration cannot drift apart.
abstract final class OnboardingFlow {
  static const int version = 3;

  /// Fast-start onboarding asks only for the essentials needed to enter feed:
  /// profile owner, location, identity, Islamic basics, and first photo/privacy.
  /// Deeper compatibility fields are completed later from Edit Profile.
  static const int selfCompleteAt = 5;
  static const int guardianCompleteAt = 5;
  static const int profileForWhomStep = 0;
  static const int quickLocationStepIndex = 1;
  static const int basicIdentityStep = 2;
  static const int islamicIdentityStep = 3;
  static const int photoUploadStep = 4;

  static int completeAt(bool isGuardianPath) =>
      isGuardianPath ? guardianCompleteAt : selfCompleteAt;

  static int quickLocationStep(bool isGuardianPath) => quickLocationStepIndex;

  /// Continue, Retry and restoring the photo step must use the same rules.
  /// Lifestyle details are optional and belong to Edit Profile.
  static List<String> missingIslamicIdentityFields({
    required DeenLevel? deenLevel,
    required bool? praysFiveDaily,
  }) =>
      [
        if (deenLevel == null) 'Deen level',
        if (praysFiveDaily == null) 'Five daily prayers',
      ];

  static bool hasValidLocation(OnboardingData data) =>
      data.countryCode?.trim().isNotEmpty == true &&
      data.cityName?.trim().isNotEmpty == true &&
      data.lat != null &&
      data.lng != null;

  /// Mirrors the database migration for rows created by the legacy flow.
  static int migrateLegacyStep({
    required int legacyStep,
    required bool isGuardianPath,
    required bool wasComplete,
    required bool hasValidLocation,
  }) {
    if (wasComplete) return completeAt(isGuardianPath);
    if (!hasValidLocation) return quickLocationStep(isGuardianPath);
    return legacyStep >= completeAt(isGuardianPath)
        ? completeAt(isGuardianPath)
        : legacyStep.clamp(0, completeAt(isGuardianPath) - 1);
  }
}
