import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/onboarding/onboarding_cubit.dart';
import 'package:silarah/core/cubits/onboarding/onboarding_state.dart';
import 'package:silarah/core/models/onboarding_data.dart';
import 'package:silarah/core/onboarding/onboarding_flow.dart';
import 'package:silarah/core/services/supabase_service.dart';
import 'package:silarah/features/onboarding/screens/islamic_identity_screen.dart';
import 'package:silarah/features/onboarding/screens/photo_upload_screen.dart';
import 'package:silarah/features/onboarding/widgets/onboarding_scaffold.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

OnboardingData signupFixture(Gender gender, ProfileFor owner) => OnboardingData(
    profileFor: owner,
    gender: gender,
    wardRelationship: owner == ProfileFor.guardian
        ? (gender == Gender.male ? 'son' : 'daughter')
        : null,
    guardianEmail:
        owner == ProfileFor.guardian ? 'guardian@example.invalid' : null,
    countryCode: 'IN',
    cityName: 'Mumbai',
    stateName: 'Maharashtra',
    cityId: '123',
    lat: 19.076,
    lng: 72.878,
    firstName: 'Test',
    lastName: 'Profile',
    motherTongue: 'English',
    heightCm: 170,
    dateOfBirth: DateTime(1996, 1, 1),
    sect: Sect.sunni,
    subSect: 'Hanafi',
    beardStyle: gender == Gender.male ? 'yes' : null,
    hijabStyle: gender == Gender.female ? 'Always' : null,
    religiousLeadership: gender == Gender.male ? 'leads_prayer' : null,
    isRevert: 'yes');

/// Only HTTP is simulated. The screen, validation, mapping, recovery and
/// completion paths all use the same code as the release.
void registerSignupChecks({required bool onDevice}) {
  for (final gender in Gender.values) {
    for (final owner in ProfileFor.values) {
      for (final answer in [true, false]) {
        final name = '${gender.name} ${owner.name} prayer=$answer';
        testWidgets('signup through photo and completion: $name', (t) async {
          SharedPreferences.setMockInitialValues({});
          final steps = <int>[];
          final saves = <Map<String, dynamic>>[];
          final calls = <String>[];
          var failOnce = !answer;
          // Supabase starts a JSON isolate. Set it up outside the widget
          // test clock so teardown can receive its real completion event.
          final client = (await t.runAsync(() async => SupabaseClient(
                  'https://signup.example.invalid', 'fixture-key',
                  authOptions: const AuthClientOptions(autoRefreshToken: false),
                  httpClient: MockClient((req) async {
                final method = req.url.pathSegments.last;
                calls.add(method);
                http.Response reply(Object value, [int status = 200]) =>
                    http.Response(jsonEncode(value), status,
                        headers: {'content-type': 'application/json'},
                        request: req);
                if (method == 'my_profile_private') {
                  return reply([
                    {'id': 'fixture'}
                  ]);
                }
                if (method == 'advance_onboarding_step_monotonic') {
                  steps.add(jsonDecode(req.body)['p_step'] as int);
                }
                if (method == 'save_my_profile_bundle') {
                  saves.add(jsonDecode(req.body)['p_profile_fields']
                      as Map<String, dynamic>);
                  if (failOnce) {
                    failOnce = false;
                    return reply(
                        {'message': 'temporary test failure', 'code': 'P0001'},
                        400);
                  }
                }
                return reply(<String, dynamic>{});
              }))))!;
          await client.auth.setInitialSession(jsonEncode({
            'access_token': 'fixture-access-token',
            'refresh_token': 'fixture-refresh-token',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': '00000000-0000-0000-0000-000000000012',
              'aud': 'authenticated',
              'created_at': '2026-01-01T00:00:00Z',
              'app_metadata': {},
              'user_metadata': {}
            }
          }));
          SupabaseService.initializeForTesting(client);
          final auth = AuthCubit();
          final signup = OnboardingCubit(authCubit: auth);
          addTearDown(() async {
            await signup.close();
            await auth.close();
            SupabaseService.reset();
            await client.dispose();
          });
          final seed = signupFixture(gender, owner).copyWith(
              deenLevel: DeenLevel.practicing,
              praysFiveDaily: answer,
              smokingHabit: answer ? null : 'Never');
          signup.markActive(0, seed);
          for (var step = 0;
              step < OnboardingFlow.islamicIdentityStep;
              step++) {
            expect(await signup.saveAndAdvance(seed), isTrue,
                reason: 'step $step');
          }
          signup.markActive(OnboardingFlow.islamicIdentityStep, seed);
          Future<void> show(Widget page) async {
            await t.pumpWidget(MultiBlocProvider(
                providers: [
                  BlocProvider<AuthCubit>.value(value: auth),
                  BlocProvider<OnboardingCubit>.value(value: signup)
                ],
                child: MaterialApp(
                    localizationsDelegates:
                        AppLocalizations.localizationsDelegates,
                    supportedLocales: AppLocalizations.supportedLocales,
                    home: page)));
            // The photo picker pulses continuously. Wait for its entrance.
            await t.pump();
            await t.pump(const Duration(milliseconds: 600));
          }

          await show(const IslamicIdentityScreen());
          final host = find.byType(OnboardingScaffold);
          final page = t.widget<OnboardingScaffold>(host);
          final l = AppLocalizations.of(t.element(host));
          expect(page.isCtaEnabled, isTrue);
          for (final label in [
            l.onboarding_label_diet,
            l.onboarding_label_smoking,
            l.onboarding_label_hookah,
            l.onboarding_label_vaping
          ]) {
            expect(find.text(label), findsNothing);
          }
          await t.tap(find.text(page.ctaLabel));
          await t.pumpAndSettle();
          if (!answer) {
            expect(signup.state, isA<OnboardingError>());
            expect(steps, [1, 2, 3]);
            expect(saves, hasLength(1));
            await t.tap(find.text('Retry'));
            await t.pumpAndSettle();
          }
          expect(signup.state, isA<OnboardingSaved>());
          expect((signup.state as OnboardingSaved).step,
              OnboardingFlow.photoUploadStep);
          expect(saves, hasLength(answer ? 1 : 2));
          for (final patch in saves) {
            expect(patch, {
              'sect': 'sunni',
              'sub_sect': 'Hanafi',
              'deen_level': 'practicing',
              'prays_five_daily': answer,
              'is_revert': 'yes',
              if (gender == Gender.male) ...{
                'beard': 'yes',
                'religious_leadership': 'leads_prayer'
              },
              if (gender == Gender.female) 'hijab': 'always',
            });
          }
          final saved = signup.currentData;
          expect(saved.smokingHabit, seed.smokingHabit);
          expect(saved.dietType, isNull);
          signup.markActive(OnboardingFlow.photoUploadStep, saved);
          expect((signup.state as OnboardingActive).step,
              OnboardingFlow.photoUploadStep);
          await show(const PhotoUploadScreen());
          expect(t.widget<OnboardingScaffold>(host).isCtaEnabled, isFalse);
          if (gender == Gender.female) {
            expect(find.text(l.photo_privacy_label), findsOneWidget);
          }
          await t.pumpWidget(const SizedBox.shrink());
          expect(await signup.saveAndAdvance(saved), isFalse);
          final photo = saved.copyWith(photoLocalPaths: ['fixture.jpg']);
          expect(await signup.saveAndAdvance(photo), isFalse);
          expect(
              await signup.saveAndAdvance(
                  photo.copyWith(photoPrivacy: PhotoPrivacy.requestOnly)),
              isTrue);
          expect(steps, [1, 2, 3, 4, 5]);
          expect(signup.state, isA<OnboardingComplete>());
          expect(
              calls,
              containsAllInOrder([
                'save_onboarding_profile_type',
                'save_onboarding_location',
                'save_basic_identity_step',
                'save_my_profile_bundle',
                'complete_onboarding_profile'
              ]));
          if (onDevice) debugPrintSynchronously('SILARAH_SIGNUP_OK $name');
        });
      }
    }
  }
}
