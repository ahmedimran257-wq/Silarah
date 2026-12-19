import 'package:silarah/l10n/browse_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_cubit.dart';
import 'package:silarah/core/cubits/discovery/discovery_filter.dart';
import 'package:silarah/core/cubits/onboarding/onboarding_cubit.dart';
import 'package:silarah/core/cubits/subscription/subscription_cubit.dart';
import 'package:silarah/core/cubits/subscription/subscription_state.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/core/widgets/inputs/city_search_field.dart';
import 'package:silarah/core/widgets/inputs/region_search_field.dart';
import 'package:silarah/features/home/screens/subscription_screen.dart';
import 'package:silarah/features/home/screens/edit_profile_screen.dart';
import 'package:silarah/features/home/widgets/discovery_empty_state.dart';
import 'package:silarah/features/home/widgets/discovery_filter_bar.dart';
import 'package:silarah/features/home/widgets/discovery_filter_sheet.dart';
import 'package:silarah/features/onboarding/screens/quick_location_screen.dart';
import 'package:silarah/l10n/digits.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/ui_copy.dart';

class _RadiusFeed extends DiscoveryFeedCubit {
  _RadiusFeed() {
    emit(state.copyWith(
        activeFilter: const DiscoveryFilter(maxDistanceKm: 125)));
  }
}

class _ActiveSubscription extends SubscriptionCubit {
  _ActiveSubscription() {
    emit(const SubscriptionState(status: SubscriptionStatus.active));
  }
}

Future<void> openSheet(
  WidgetTester tester, {
  bool premium = false,
  DiscoveryFilter filter = DiscoveryFilter.empty,
  String language = 'en',
  double scale = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 760);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MultiBlocProvider(
    providers: [
      BlocProvider<AuthCubit>(create: (_) => AuthCubit()),
      BlocProvider<SubscriptionCubit>(
          create: (_) => premium ? _ActiveSubscription() : SubscriptionCubit()),
    ],
    child: MaterialApp(
      theme: AppTheme.forMode(SilarahThemeMode.oled),
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
          body: DiscoveryFilterSheet(
              initial: filter, scrollToSection: 'all_india')),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> selectArea(WidgetTester tester, IndiaSearchArea area) async {
  final selector = find.byType(PopupMenuButton<IndiaSearchArea>);
  await tester.ensureVisible(selector);
  await tester.pumpAndSettle();
  final bounds = tester.getRect(selector);
  // A wrapped label can extend below the scroll viewport. Tap its visible top.
  await tester.tapAt(Offset(bounds.center.dx, bounds.top + 10));
  await tester.pumpAndSettle();
  final item = find.byWidgetPredicate(
      (w) => w is PopupMenuItem<IndiaSearchArea> && w.value == area);
  await tester.ensureVisible(item);
  await tester.tap(item);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets(
      'free geography includes radius and switching back to a named place',
      (tester) async {
    await openSheet(tester);
    expect(find.text('Across India'), findsOneWidget);
    expect(find.text('25km'), findsNothing);
    expect(find.byType(RegionSearchField), findsNothing);
    await selectArea(tester, IndiaSearchArea.sameState);
    expect(find.text('Same State / Region'), findsOneWidget);
    await selectArea(tester, IndiaSearchArea.radius);
    expect(find.byType(SubscriptionScreen), findsNothing);
    expect(find.text('Within 50 km'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    await selectArea(tester, IndiaSearchArea.place);
    expect(find.text('Choose a place'), findsOneWidget);
    expect(find.byType(RegionSearchField), findsOneWidget);
    expect(find.byType(CitySearchField), findsOneWidget);
    await selectArea(tester, IndiaSearchArea.acrossIndia);
    expect(find.byType(CitySearchField), findsNothing);
  });

  testWidgets(
      'Premium radius restores a saved distance and switches back to free geography',
      (tester) async {
    await openSheet(tester,
        premium: true, filter: const DiscoveryFilter(distanceLabel: '25km'));
    expect(find.text('Within 25 km'), findsOneWidget);
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(125);
    await tester.pump();
    expect(find.text('Within 125 km'), findsOneWidget);
    await selectArea(tester, IndiaSearchArea.sameCity);
    expect(find.text('Same City'), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
    await selectArea(tester, IndiaSearchArea.radius);
    expect(find.text('Within 50 km'), findsOneWidget);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    final language = locale.languageCode;
    testWidgets('free filters combine in a narrow $language layout',
        (tester) async {
      await openSheet(tester, language: language, scale: 1.4);
      final context = tester.element(find.byType(DiscoveryFilterSheet));
      final l = AppLocalizations.of(context);
      Future<void> choose(String text, {bool last = false}) async {
        final all = find.text(localizeDigits(text, language));
        final item = last ? all.last : all.first;
        if (all.evaluate().isEmpty) {
          final scrollable = find
              .descendant(
                  of: find.byType(ListView).first,
                  matching: find.byType(Scrollable))
              .first;
          final state = tester.state<ScrollableState>(scrollable);
          state.position.jumpTo(0);
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(all, 180, scrollable: scrollable);
        }
        await Scrollable.ensureVisible(tester.element(item), alignment: .45);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await choose(l.search_activity);
      await choose(l.search_fortnight);
      await choose(l.search_week, last: true);
      await choose(l.search_plans);
      await choose(l.search_sixMonths);
      await choose(l.search_discuss);
      expect(
          find.text(localizeDigits(
              context.uiCopyWith('Apply {count} filters', {'count': 4}),
              language)),
          findsOneWidget);
      await choose(l.search_faith);
      await choose(context.uiCopy('Photo verified'));
      await choose(l.search_family);
      await choose(l.search_details);
      expect(find.byType(SubscriptionScreen), findsNothing);
      expect(
          find.text(localizeDigits(
              context.uiCopyWith('Apply {count} filters', {'count': 5}),
              language)),
          findsOneWidget);
      await choose(context.uiCopy('Clear All'));
      expect(find.text(context.uiCopy('Show all profiles')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('location menu fits a narrow phone with large $language text',
        (tester) async {
      await openSheet(tester, language: language, scale: 1.6, premium: true);
      await tester.tap(find.byType(PopupMenuButton<IndiaSearchArea>));
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<IndiaSearchArea>), findsNWidgets(5));
      final context = tester.element(find.byType(IndiaLocationSelector));
      for (final option in IndiaSearchArea.values) {
        final label = option.label(context);
        if (language != 'en') {
          final english = <IndiaSearchArea, String>{
            IndiaSearchArea.acrossIndia: 'Across India',
            IndiaSearchArea.sameCity: 'Same City',
            IndiaSearchArea.sameState: 'Same State / Region',
            IndiaSearchArea.place: 'Choose a state, city or village',
            IndiaSearchArea.radius: 'Distance radius',
          };
          expect(label, isNot(english[option]), reason: '$language: $option');
        }
        expect(find.text(label), findsWidgets);
      }
      final place = find.byWidgetPredicate((w) =>
          w is PopupMenuItem<IndiaSearchArea> &&
          w.value == IndiaSearchArea.place);
      await tester.ensureVisible(place);
      await tester.tap(place);
      await tester.pumpAndSettle();
      expect(find.text(context.uiCopy('Choose a place')), findsOneWidget);
      final sheetScroll = find
          .descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable))
          .first;
      await tester.scrollUntilVisible(find.byType(CitySearchField), 90,
          scrollable: sheetScroll);
      for (final hint in [
        'Search any Indian state or UT',
        'Search for a city or village'
      ]) {
        expect(
            find.byWidgetPredicate((w) =>
                w is TextField &&
                w.decoration?.hintText == context.uiCopy(hint)),
            findsOneWidget,
            reason: '$language: $hint');
      }
      tester.state<ScrollableState>(sheetScroll).position.jumpTo(0);
      await tester.pumpAndSettle();
      await selectArea(tester, IndiaSearchArea.radius);
      expect(
          find.text(localizeDigits(
              context.uiCopyWith('Within {km} km', {'km': 50}), language)),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('updated location copy renders throughout the app in $language',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Future<BuildContext> show(Widget screen) async {
        await tester.pumpWidget(MultiBlocProvider(
          providers: [
            BlocProvider<AuthCubit>(create: (_) => AuthCubit()),
            BlocProvider<OnboardingCubit>(
                create: (ctx) =>
                    OnboardingCubit(authCubit: ctx.read<AuthCubit>())),
            BlocProvider<DiscoveryFeedCubit>(create: (_) => _RadiusFeed()),
          ],
          child: MaterialApp(
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(body: screen),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        return tester.element(find.byType(screen.runtimeType));
      }

      var context = await show(const QuickLocationScreen());
      const signup =
          'Choose the city or village where you live. Discover starts across {country}.';
      const editor =
          'Members can find your profile by this location. Discover starts across India.';
      const benefit = 'Distance radius and trust filters';
      if (language != 'en') {
        for (final source in [
          'India',
          signup,
          editor,
          benefit,
          'Within {km} km',
          'LOCATION IN INDIA',
          'Choose a place',
          'Search any Indian state or UT',
          'Search for a city or village',
          'Verifying city…',
          'Show all profiles',
          'Apply 1 filter',
          'Apply {count} filters'
        ]) {
          expect(UiCopy.hasTranslation(language, source), isTrue,
              reason: '$language: $source');
        }
      }
      final country = context.uiCopy('India');
      expect(find.text(context.uiCopyWith(signup, {'country': country})),
          findsOneWidget);
      expect(find.text(country), findsWidgets);
      context = await show(const EditProfileScreen());
      expect(find.text(context.uiCopy(editor)), findsOneWidget);
      final editorFields = find.descendant(
          of: find.byType(EditProfileScreen),
          matching: find.byType(SingleChildScrollView));
      expect(
          tester.getSize(editorFields.first).height,
          greaterThan(
              tester.getSize(find.byType(EditProfileScreen)).height / 2));
      context = await show(const DiscoveryFilterBar());
      expect(
          find.text(localizeDigits(
              context.uiCopyWith('Within {km} km', {'km': 125}), language)),
          findsOneWidget);
      for (final filter in [
        DiscoveryFilter.empty,
        const DiscoveryFilter(stateName: 'Telangana')
      ]) {
        context = await show(DiscoveryEmptyState(
            filter: filter,
            onClearFilters: () {},
            onRefresh: () {},
            onAdjustFilters: (_) {}));
        final copy = AppLocalizations.of(context);
        final message = filter.isActive
            ? copy.discovery_empty_filtered_subtitle
            : copy.discovery_empty_subtitle;
        expect(find.text(message), findsOneWidget);
        if (language != 'en') {
          final english = lookupAppLocalizations(const Locale('en'));
          expect(
              message,
              isNot(filter.isActive
                  ? english.discovery_empty_filtered_subtitle
                  : english.discovery_empty_subtitle));
        }
      }
      for (final female in [false, true]) {
        context = await show(SingleChildScrollView(
            child: PremiumIncludedFeatures(isFemale: female)));
        expect(find.text(context.uiCopy(benefit)), findsNothing);
        expect(find.text(context.uiCopy('Save multiple filter presets')),
            findsNothing);
        expect(find.text(context.uiCopy('Unlimited profile browsing')),
            findsNothing);
        expect(find.text(BrowseText.free(context)), findsOneWidget);
      }
    });
  }
}
