import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/data/education_levels.dart';
import 'package:silarah/core/services/filter_preset_service.dart';
import 'package:silarah/core/cubits/onboarding/onboarding_cubit.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/core/widgets/buttons/silarah_primary_button.dart';
import 'package:silarah/core/widgets/silarah_empty_state.dart';
import 'package:silarah/features/home/screens/edit_profile_screen.dart';
import 'package:silarah/features/home/screens/my_profile_screen.dart';
import 'package:silarah/features/home/widgets/profile_quality_card.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/member_journey_copy.dart';
import 'package:silarah/l10n/ui_copy.dart';

const _picker = ValueKey('profile-section-picker');

Widget _host(Widget child,
    {Locale locale = const Locale('en'),
    SilarahThemeMode mode = SilarahThemeMode.oled,
    double scale = 1.0}) {
  AppColors.activate(mode);
  return MultiBlocProvider(
    providers: [
      BlocProvider<AuthCubit>(create: (_) => AuthCubit()),
      BlocProvider<OnboardingCubit>(
          create: (ctx) => OnboardingCubit(authCubit: ctx.read<AuthCubit>())),
    ],
    child: MaterialApp(
      theme: AppTheme.forMode(mode),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale), disableAnimations: true),
          child: child!),
      home: Scaffold(body: child),
    ),
  );
}

void _size(WidgetTester tester, {Size size = const Size(320, 640)}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Future<void> _draw(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => AppColors.activate(SilarahThemeMode.ivoryEmerald));
  test(
      'profile, Discover and existing saved searches use the same education order',
      () {
    for (var rank = 1; rank <= 7; rank++) {
      final value = educationLabelForRank(rank);
      expect(educationRankFor(value), rank);
      expect(FilterPreset.fromJson({'educationMin': value}).filter.educationMin,
          value);
    }
    for (final entry in {
      "Matric": 2,
      "Intermediate": 3,
      "Bachelor's": 5,
      "Master's": 6,
      "PhD": 7
    }.entries) {
      final search =
          FilterPreset.fromJson({'name': 'family', 'educationMin': entry.key});
      expect(search.filter.educationMin, educationLabelForRank(entry.value));
      expect(
          educationRankFor(
              FilterPreset.fromJson(search.toJson()).filter.educationMin),
          entry.value);
    }
    expect(educationRankFor('Any'), isNull);
    expect(educationRankFor(null), isNull);
  });
  test('the completion actions target the actual fields', () {
    expect(ProfileQualityStep.bio.section, ProfileSection.about);
    expect(ProfileQualityStep.education.section, ProfileSection.education);
    expect(ProfileQualityStep.family.section, ProfileSection.family);
    expect(ProfileQualityStep.deen.section, ProfileSection.faith);
    expect(
        ProfileQualityStep.partnerPreferences.section, ProfileSection.partner);
    expect(ProfileQualityStep.languages.section, ProfileSection.languages);
    expect(ProfileQualityStep.income.section, ProfileSection.income);
    expect(ProfileQualityStep.values.where((step) => step.opensPhotos),
        [ProfileQualityStep.photo, ProfileQualityStep.secondPhoto]);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    final language = locale.languageCode;
    if (language != 'en') {
      test('section titles and actions translated in $language', () {
        final labels = {
          ...memberJourneyCopy['ar']!.keys,
          for (final section in ProfileSection.values) section.label,
          'Prefer not to say',
          ...educationLevels,
          'Always',
          'Sometimes',
          'Describe yourself with honesty and dignity.',
          'e.g. Software Engineer',
          'No saved profiles yet',
          'per month',
          'for 3 months',
          'Billed monthly',
          'Billed every 3 months',
          'Chat',
          'Sign Out'
        };
        final missing = labels
            .where((key) => !UiCopy.hasTranslation(language, key))
            .toList();
        expect(missing, isEmpty);
      });
    }
    for (final mode in SilarahThemeMode.values) {
      testWidgets('large text editor and sections $language ${mode.name}',
          (tester) async {
        _size(tester);
        await tester.pumpWidget(_host(
            const EditProfileScreen(initialSection: ProfileSection.about),
            locale: locale,
            mode: mode,
            scale: 1.45));
        await _draw(tester);
        final picker = find.byKey(_picker);
        final ctx = tester.element(picker);
        expect(find.text(ctx.uiCopy('About')), findsWidgets);
        final bio = tester.widget<TextField>(find.byType(TextField).first);
        expect(bio.decoration!.hintText,
            ctx.uiCopy('Describe yourself with honesty and dignity.'));
        if (language == 'ur' || language == 'ar' || language == 'hi') {
          expect(find.text('Gaming'), findsNothing);
        }
        await tester.tap(picker);
        await _draw(tester);
        expect(find.text(ctx.uiCopy('Profile sections')), findsOneWidget);
        final faith = find.byIcon(ProfileSection.faith.icon).first;
        await tester.ensureVisible(faith);
        await _draw(tester);
        await tester.tap(faith);
        await _draw(tester);
        expect(find.text(ctx.uiCopy('Faith & lifestyle')), findsWidgets);
        expect(find.text(ctx.uiCopy('Profile sections')), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final section in ProfileSection.values) {
    testWidgets('compact editor can reach the end of ${section.name}',
        (tester) async {
      _size(tester);
      await tester.pumpWidget(_host(EditProfileScreen(initialSection: section),
          locale: const Locale('ur'), scale: 1.5));
      await _draw(tester);
      final fields = find.descendant(
          of: find.byType(EditProfileScreen),
          matching: find.byType(SingleChildScrollView));
      expect(fields, findsWidgets);
      await tester.drag(fields.first, const Offset(0, -1800));
      await _draw(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(_picker), findsOneWidget);
    });
  }
  testWidgets('draft survives section changes, keep editing and discard',
      (tester) async {
    _size(tester, size: const Size(390, 800));
    await tester.pumpWidget(_host(Builder(
        builder: (ctx) => TextButton(
            onPressed: () => Navigator.of(ctx).push(MaterialPageRoute(
                builder: (_) => const EditProfileScreen(
                    initialSection: ProfileSection.about))),
            child: const Text('open')))));
    await tester.tap(find.text('open'));
    await _draw(tester);
    const bio = 'I enjoy taking long walks and reading books with my family.';
    expect(find.textContaining('50 characters'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, bio);
    await _draw(tester);
    expect(find.textContaining('50 characters'), findsNothing);
    Future<void> choose(ProfileSection section) async {
      await tester.tap(find.byKey(_picker));
      await _draw(tester);
      final target = find.byIcon(section.icon).first;
      await tester.ensureVisible(target);
      await _draw(tester);
      await tester.tap(target);
      await _draw(tester);
    }

    await choose(ProfileSection.languages);
    await tester.tap(find.byType(FilterChip).first);
    await _draw(tester);
    expect(tester.widget<FilterChip>(find.byType(FilterChip).first).selected,
        isTrue);
    await choose(ProfileSection.about);
    expect(find.text(bio), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _draw(tester);
    await tester.tap(find.text('Keep editing'));
    await _draw(tester);
    expect(find.text(bio), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _draw(tester);
    await tester.tap(find.text('Discard'));
    await _draw(tester);
    expect(find.byType(EditProfileScreen), findsNothing);
  });
  testWidgets('sign out requires clear confirmation and cancel keeps session',
      (tester) async {
    _size(tester);
    bool? confirmed;
    await tester.pumpWidget(_host(
        Builder(
            builder: (ctx) => TextButton(
                onPressed: () async {
                  confirmed = await confirmProfileSignOut(ctx);
                },
                child: const Text('ask'))),
        scale: 1.65));
    for (final approve in [false, true]) {
      await tester.tap(find.text('ask'));
      await _draw(tester);
      final action = find.text(approve ? 'Sign Out' : 'Cancel');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await _draw(tester);
      expect(confirmed, approve);
    }
  });
  testWidgets('empty state can scroll to its action on a short phone',
      (tester) async {
    _size(tester, size: const Size(320, 300));
    int taps = 0;
    await tester.pumpWidget(_host(
        SilarahEmptyState(
            visual: SilarahEmptyVisual.calls,
            title: 'Your calls will appear here',
            subtitle:
                'Call a match from your chat. Calls are private and never recorded.',
            ctaLabel: 'Open chats',
            onCta: () => taps++),
        scale: 1.65));
    await _draw(tester);
    await tester.ensureVisible(find.text('Open chats'));
    await tester.tap(find.text('Open chats'));
    expect(taps, 1);
  });
  testWidgets('long primary action wraps and disabled button cannot fire',
      (tester) async {
    _size(tester);
    int taps = 0;
    const label = 'Continue with the selected language';
    for (final enabled in [false, true]) {
      await tester.pumpWidget(_host(
          Center(
              child: SilarahPrimaryButton(
                  label: label,
                  icon: Icons.translate,
                  enabled: enabled,
                  onTap: () => taps++)),
          scale: 1.75));
      await _draw(tester);
      expect(tester.getSize(find.byType(SilarahPrimaryButton)).height,
          greaterThan(56));
      await tester.tap(find.text(label), warnIfMissed: enabled);
      expect(taps, enabled ? 1 : 0);
    }
  });
  testWidgets(
      'the next step reserves the position of Edit profile while loading',
      (tester) async {
    _size(tester, size: const Size(390, 844));
    Future<double> draw(bool ready) async {
      await tester.pumpWidget(_host(Column(children: [
        ProfileQualityCard(
            score: ready ? 40 : 0,
            stepsKnown: ready,
            loadingSteps: !ready,
            nextStep: ready ? ProfileQualityStep.bio : null,
            onNextStep: (_) {},
            avatar: const SizedBox(),
            name: 'Test member',
            subtitle: 'India',
            tips: ProfileRankTips(
                photoVerified: false,
                approvedPhotoCount: 1,
                bioLength: 0,
                guardianLinked: false,
                onVerify: () {},
                onPhotos: () {},
                onBio: () {},
                onGuardian: () {})),
        const Text('Edit profile')
      ])));
      await _draw(tester);
      expect(find.byKey(const ValueKey('profile-step-loading')),
          ready ? findsNothing : findsOneWidget);
      return tester.getTopLeft(find.text('Edit profile')).dy;
    }

    final initial = await draw(false);
    final loaded = await draw(true);
    expect((loaded - initial).abs(), lessThan(14));
  });
  testWidgets('unknown score never announces a spurious zero', (tester) async {
    await tester.pumpWidget(_host(ProfileQualityCard(
        score: 0,
        stepsKnown: false,
        nextStep: null,
        onNextStep: (_) {},
        avatar: const SizedBox(),
        name: 'Test member',
        subtitle: 'India')));
    await _draw(tester);
    expect(find.text('0%'), findsNothing);
    expect(find.text('Your profile is complete'), findsNothing);
  });
}
