import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/onboarding/onboarding_cubit.dart';
import 'package:silarah/core/cubits/onboarding/onboarding_state.dart';
import 'package:silarah/core/models/onboarding_data.dart';
import 'package:silarah/core/onboarding/onboarding_flow.dart';
import 'package:silarah/core/services/photo_verification_service.dart';
import 'package:silarah/core/widgets/cards/silarah_profile_card.dart';

import 'support/signup_step_checks.dart';

void main() {
  registerSignupChecks(onDevice: false);
  test('step four still requires both visible answers', () async {
    SharedPreferences.setMockInitialValues({});
    final auth = AuthCubit();
    final signup = OnboardingCubit(authCubit: auth);
    addTearDown(auth.close);
    addTearDown(signup.close);
    final base = signupFixture(Gender.female, ProfileFor.myself);
    for (final seed in [
      base,
      base.copyWith(praysFiveDaily: false),
      base.copyWith(deenLevel: DeenLevel.moderate)
    ]) {
      signup.markActive(OnboardingFlow.photoUploadStep, seed);
      expect((signup.state as OnboardingActive).step,
          OnboardingFlow.islamicIdentityStep);
      expect(await signup.saveAndAdvance(seed), isFalse);
      expect((signup.state as OnboardingError).message,
          'Please complete all required Islamic identity details.');
    }
  });

  test('all combinations of existing optional lifestyle answers allow resume',
      () {
    final auth = AuthCubit();
    final signup = OnboardingCubit(authCubit: auth);
    addTearDown(auth.close);
    addTearDown(signup.close);
    final base = signupFixture(Gender.male, ProfileFor.myself);
    for (int mask = 0; mask < 16; mask++) {
      signup.markActive(
          OnboardingFlow.photoUploadStep,
          base.copyWith(
              deenLevel: DeenLevel.moderate,
              praysFiveDaily: false,
              dietType: mask & 1 == 1 ? 'halal_only' : null,
              smokingHabit: mask & 2 == 2 ? 'Never' : null,
              vapingHabit: mask & 4 == 4 ? 'Never' : null,
              hookahHabit: mask & 8 == 8 ? 'Never' : null));
      expect((signup.state as OnboardingActive).step,
          OnboardingFlow.photoUploadStep);
    }
  });

  for (final state in PhotoVerificationState.values) {
    testWidgets('only active photo approval shows a badge for ${state.name}',
        (t) async {
      for (final paused in [false, true]) {
        final status = PhotoVerificationStatus(
            state: state,
            canSubmit: false,
            photoVerifiedAt: state == PhotoVerificationState.approved
                ? DateTime.utc(2026)
                : null,
            pausedAt: paused ? DateTime.utc(2026, 2) : null);
        await t.pumpWidget(MaterialApp(
            home: Scaffold(
                body: SilarahProfileCard(
                    displayName: 'Fixture',
                    age: 26,
                    cityName: 'Delhi',
                    isVerified: status.isApproved))));
        expect(
            find.byIcon(Icons.verified_outlined),
            state == PhotoVerificationState.approved && !paused
                ? findsOneWidget
                : findsNothing);
      }
    });
  }
}
