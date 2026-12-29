import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/onboarding/onboarding_cubit.dart';
import 'package:silarah/core/models/onboarding_data.dart';
import 'package:silarah/core/services/photo_verification_service.dart';
import 'package:silarah/core/widgets/cards/silarah_profile_card.dart';
import 'package:silarah/features/onboarding/screens/islamic_identity_screen.dart';
import 'package:silarah/features/onboarding/screens/photo_upload_screen.dart';
import 'package:silarah/features/onboarding/widgets/onboarding_scaffold.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

class _Signup extends OnboardingCubit {
  _Signup(AuthCubit auth, this.seed) : super(authCubit: auth);
  final OnboardingData seed;
  OnboardingData? saved;
  @override
  OnboardingData get currentData => seed;
  @override
  Future<bool> saveAndAdvance(OnboardingData updatedData) async {
    saved = updatedData;
    return true;
  }
}

void main() {
  for (final gender in Gender.values) {
    testWidgets(
        'faith step allows omitted habits and preserves existing choices for ${gender.name}',
        (t) async {
      SharedPreferences.setMockInitialValues({});
      final auth = AuthCubit();
      final seed = OnboardingData(
          gender: gender,
          deenLevel: DeenLevel.practicing,
          praysFiveDaily: false,
          smokingHabit: gender == Gender.male ? 'Never' : null);
      final signup = _Signup(auth, seed);
      addTearDown(auth.close);
      addTearDown(signup.close);
      Future<void> show(Widget page) async {
        await t.pumpWidget(MultiBlocProvider(
            providers: [
              BlocProvider<AuthCubit>.value(value: auth),
              BlocProvider<OnboardingCubit>.value(value: signup),
            ],
            child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: page)));
        await t.pump();
      }

      await show(const IslamicIdentityScreen());
      final host = find.byType(OnboardingScaffold);
      final page = t.widget<OnboardingScaffold>(host);
      expect(page.isCtaEnabled, isTrue);
      final l = AppLocalizations.of(t.element(host));
      for (final label in [
        l.onboarding_label_diet,
        l.onboarding_label_smoking,
        l.onboarding_label_hookah,
        l.onboarding_label_vaping
      ]) {
        expect(find.text(label), findsNothing);
      }
      page.onCta!();
      await t.pump();
      expect(signup.saved, isNotNull);
      expect(signup.saved!.smokingHabit, seed.smokingHabit);
      expect(signup.saved!.dietType, isNull);
      expect(signup.saved!.praysFiveDaily, isFalse);
      await show(const PhotoUploadScreen());
      expect(t.widget<OnboardingScaffold>(host).isCtaEnabled, isFalse);
      if (gender == Gender.female) {
        expect(find.text(l.photo_privacy_label), findsOneWidget);
      }
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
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
