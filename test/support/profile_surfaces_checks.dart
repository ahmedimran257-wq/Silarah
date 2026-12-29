import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/account_standing/account_standing_cubit.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/interests/interests_cubit.dart';
import 'package:silarah/core/cubits/interests/interests_state.dart';
import 'package:silarah/core/cubits/notifications/notifications_cubit.dart';
import 'package:silarah/core/cubits/onboarding/onboarding_cubit.dart';
import 'package:silarah/core/cubits/subscription/subscription_cubit.dart';
import 'package:silarah/core/models/discovery_profile.dart';
import 'package:silarah/core/models/interest_note.dart';
import 'package:silarah/core/models/onboarding_data.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/core/widgets/buttons/silarah_pressable.dart';
import 'package:silarah/features/home/screens/interests_screen.dart';
import 'package:silarah/features/home/screens/my_profile_screen.dart';
import 'package:silarah/features/home/screens/profile_detail_screen.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/ui_copy.dart';

// Entirely local. Never initialize Supabase or send anything to another member.
const _profile = DiscoveryProfile(
  id: '00000000-0000-0000-0000-000000000456',
  firstName: 'Amina',
  lastNameInitial: 'K',
  age: 27,
  cityName: 'Hyderabad',
  bio: 'I love reading and gardening.',
  isVerified: true,
  heightCm: 166,
  occupation: 'Teacher',
  education: 'Graduate',
  incomeBracket: 'private-income',
  familyOriginCity: 'private-city',
  familyType: 'Nuclear',
  sect: 'Sunni',
  motherTongue: 'Urdu',
  languages: ['English', 'Urdu'],
);

class _Owner extends OnboardingCubit {
  _Owner(AuthCubit auth) : super(authCubit: auth);
  @override
  OnboardingData get currentData => const OnboardingData(
      firstName: 'Yusuf', lastName: 'Khan', cityName: 'Mumbai');
}

class _Interests extends InterestsCubit {
  final writes = <String?>[];

  InterestEntry entry(String id, {String? note}) => InterestEntry(
      id: id,
      profile: _profile,
      note: note,
      timeAgo: '2h',
      createdAt: DateTime.now(),
      sentAt: DateTime.now());

  void inbox() => emit(InterestsState(
      received: [entry('received', note: InterestNote.values.first.wire)],
      sent: [entry('sent')],
      dailyLimit: 10,
      interestsSentToday: 1));

  @override
  Future<bool> canStartInterest() async => true;

  @override
  Future<bool> sendInterest(DiscoveryProfile profile, {String? note}) async {
    writes.add(note);
    emit(InterestsState(sent: [entry('sent', note: note)]));
    return true;
  }
}

void registerProfileChecks({required bool onDevice}) {
  for (final locale in AppLocalizations.supportedLocales) {
    for (final mode in SilarahThemeMode.values) {
      final name = '${locale.languageCode} ${mode.name}';
      testWidgets('Profile surfaces $name', (tester) async {
        SharedPreferences.setMockInitialValues({});
        final previous = AppColors.active.mode;
        addTearDown(() => AppColors.activate(previous));
        if (!onDevice) {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(320, 640);
          addTearDown(tester.view.reset);
        }
        final large = !onDevice && mode != SilarahThemeMode.oled;
        final reduced = !onDevice && mode == SilarahThemeMode.roseMarigold;
        final interests = _Interests();
        addTearDown(interests.close);

        Future<void> draw(Widget page) async {
          await tester.pumpWidget(MultiBlocProvider(
              key: UniqueKey(),
              providers: [
                BlocProvider(create: (_) => AuthCubit()),
                BlocProvider<OnboardingCubit>(
                    create: (c) => _Owner(c.read<AuthCubit>())),
                BlocProvider(create: (_) => AccountStandingCubit()),
                BlocProvider(create: (_) => NotificationsCubit()),
                BlocProvider(create: (_) => SubscriptionCubit()),
                BlocProvider<InterestsCubit>.value(value: interests),
              ],
              child: MaterialApp(
                theme: AppTheme.forMode(mode),
                locale: locale,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                        disableAnimations: reduced,
                        textScaler: TextScaler.linear(large ? 1.55 : 1)),
                    child: child!),
                home: Scaffold(body: SafeArea(child: page)),
              )));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 550));
          await tester.pump();
        }

        await draw(const MyProfileScreen());
        final edit = find.byKey(const ValueKey('my-profile-edit'));
        final preview = find.byKey(const ValueKey('my-profile-preview'));
        await tester.ensureVisible(edit);
        await tester.pump();
        expect(edit.hitTestable(), findsOneWidget);
        expect(preview.hitTestable(), findsOneWidget);
        final gesture = await tester.startGesture(tester.getCenter(edit));
        await tester.pump(const Duration(milliseconds: 140));
        await tester.pump(const Duration(milliseconds: 110));
        final scale = tester.widget<AnimatedScale>(find
            .descendant(of: edit, matching: find.byType(AnimatedScale))
            .first);
        expect(scale.scale, reduced ? equals(1.0) : lessThan(1.0));
        await gesture.cancel();
        await tester.pump();
        final trust = find.byKey(const PageStorageKey('profile-trust-checks'));
        await tester.ensureVisible(trust);
        await tester.pump();
        await tester.tap(trust);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byIcon(Icons.alternate_email_rounded), findsOneWidget);

        interests.inbox();
        await draw(const InterestsScreen());
        final received =
            find.byKey(const ValueKey('interest-profile-received'));
        expect(received.hitTestable(), findsOneWidget);
        final strings = AppLocalizations.of(tester.element(received));
        expect(find.text(InterestNote.values.first.label(strings)),
            findsOneWidget);
        expect(find.text(strings.interests_button_accept), findsOneWidget);
        await tester.tap(find.byType(Tab).last);
        await tester.pumpAndSettle();
        expect(
            find.byKey(const ValueKey('interest-profile-sent')).hitTestable(),
            findsOneWidget);

        final fresh = _Interests();
        addTearDown(fresh.close);
        await draw(BlocProvider<InterestsCubit>.value(
            value: fresh,
            child: const ProfileDetailScreen(
                profile: _profile, heroTag: 'fictional')));
        final action = find.byKey(const ValueKey('profile-primary-action'));
        expect(action.hitTestable(), findsOneWidget);
        await tester.drag(
            find.byType(CustomScrollView).first, const Offset(0, -1200));
        await tester.pumpAndSettle();
        expect(find.text('private-income'), findsNothing);
        expect(find.text('private-city'), findsNothing);
        expect(action.hitTestable(), findsOneWidget);
        await tester.tap(action);
        // Quota is resolved asynchronously before the modal route starts.
        await tester.pump();
        await tester.pumpAndSettle();
        final confirm = find.byKey(const ValueKey('confirm-note'));
        final skip = find.byKey(const ValueKey('skip-note'));
        expect(confirm.hitTestable(), findsOneWidget);
        expect(skip.hitTestable(), findsOneWidget);
        expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
        final option = InterestNote.values.last;
        final target = find.byKey(ValueKey(option));
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
        expect(confirm.hitTestable(), findsOneWidget);
        expect(skip.hitTestable(), findsOneWidget);
        expect(fresh.writes, isEmpty);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(fresh.writes, [option.wire]);
        expect(tester.widget<SilarahPressable>(action).onTap, isNull);
        expect(find.byIcon(Icons.check_rounded), findsWidgets);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        if (onDevice) debugPrintSynchronously('SILARAH_SURFACES_OK $name');
      });
    }
  }
}

void registerSurfaceCopyChecks() {
  test('All action labels and accessibility hints have localized copy', () {
    for (final locale in AppLocalizations.supportedLocales) {
      for (final key in [
        'Edit profile',
        'View profile',
        'Edit your profile',
        'View your public profile',
        'Verify photo',
        'Profile photo verified',
        'In review',
        'Trust checks',
        'Organize',
        'View {name} profile',
        'Withdraw',
        'Sending...',
        'Send interest to {name}',
        'Interest sent · Awaiting {name}',
        'Review interest',
        'Open conversation',
        'Send with Note',
        'Send without note',
        'SAVED PROFILES',
        'About',
        'Education & Career',
        'Visible after matching',
        'Faith & lifestyle',
        'Family & Future',
      ]) {
        expect(UiCopy.hasTranslation(locale.languageCode, key), isTrue,
            reason: '$locale $key');
      }
    }
  });
}
