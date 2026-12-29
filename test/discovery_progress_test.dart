import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_cubit.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_state.dart';
import 'package:silarah/core/models/discovery_profile.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/home/widgets/discovery_progress.dart';
import 'package:silarah/l10n/browse_copy.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

void main() {
  test('pages reject duplicate IDs across and within a response', () {
    DiscoveryProfile entry(String id) => DiscoveryProfile(
        id: id,
        firstName: 'Fixture',
        lastNameInitial: 'Q',
        age: 29,
        cityName: 'City');
    expect(
        unseenPageEntries(['a', 'a', 'b', 'b', 'c'].map(entry), ['a'])
            .map((e) => e.id),
        ['b', 'c']);
  });
  testWidgets('cache, briefly visible rows and moving rows do not count',
      (tester) async {
    final seen = <String>[];
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Center(
            child: SizedBox(
                height: 300,
                child: ListView.builder(
                    controller: controller,
                    itemCount: 10,
                    itemBuilder: (_, i) => DiscoveryExposure(
                        profileId: i.toString(),
                        onSeen: (id) async {
                          seen.add(id);
                          return true;
                        },
                        child: const SizedBox(height: 200)))))));
    await tester.pump(const Duration(seconds: 2));
    expect(seen, ['0']); // row 1 is half visible and row 2 is prefetched.
    controller.jumpTo(200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1900));
    controller.jumpTo(350);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1999));
    expect(seen, ['0']);
    await tester.pump(const Duration(milliseconds: 1));
    expect(seen, ['0', '2']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a visible first card counts once after two seconds, skipped and hidden cards never count',
      (t) async {
    final seen = <String>[];
    Future<void> show(String? id, {bool visible = true}) =>
        t.pumpWidget(MaterialApp(
            home: TickerMode(
                enabled: visible,
                child: DiscoveryExposure(
                    profileId: id,
                    onSeen: (v) async {
                      seen.add(v);
                      return true;
                    },
                    child: const SizedBox()))));
    await show('a');
    await t.pump(const Duration(milliseconds: 1999));
    expect(seen, isEmpty);
    await t.pump(const Duration(milliseconds: 1));
    expect(seen, ['a']);
    await show('a');
    await t.pump(const Duration(seconds: 3));
    await show('skip');
    await t.pump(const Duration(milliseconds: 450));
    await show('hidden', visible: false);
    await t.pump(const Duration(seconds: 3));
    await show(null);
    await t.pump(const Duration(seconds: 3));
    expect(seen, ['a']);
    await show('b');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump(const Duration(seconds: 3));
    expect(seen, ['a']);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(seconds: 2));
    expect(seen, ['a', 'b']);
  });
  testWidgets(
      'an overlay stops exposure and stale retries never count the replacement',
      (t) async {
    final attempted = <String>[];
    Future<void> card(String id) => t.pumpWidget(MaterialApp(
        home: DiscoveryExposure(
            profileId: id,
            onSeen: (v) async {
              attempted.add(v);
              return false;
            },
            child: const SizedBox())));
    await card('a');
    final nav = Navigator.of(t.element(find.byType(DiscoveryExposure)));
    nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 3));
    expect(attempted, isEmpty);
    nav.pop();
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    expect(attempted, ['a']);
    await card('b');
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(seconds: 6));
    await t.pump(const Duration(seconds: 10));
    expect(attempted, ['a', 'b', 'b']);
  });
  test('all supported languages cover every new label', () {
    expect(
        browseCopy.keys,
        unorderedEquals(
            AppLocalizations.supportedLocales.map((l) => l.languageCode)));
    for (final row in browseCopy.values) {
      expect(row.length, BrowseText.values.length);
      expect(row.every((s) => s.trim().isNotEmpty), isTrue);
    }
  });
  for (final locale in AppLocalizations.supportedLocales) {
    for (final mode in SilarahThemeMode.values) {
      testWidgets(
          'compact menu, empty history and filters ${locale.languageCode} ${mode.name}',
          (t) async {
        t.view.physicalSize = const Size(320, 590);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        DiscoveryLane? selected;
        bool adjust = false;
        bool hide = false;
        AppColors.activate(mode);
        await t.pumpWidget(MaterialApp(
            theme: AppTheme.forMode(mode),
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.35)),
                child: child!),
            home: Scaffold(
                appBar: AppBar(actions: [
                  DiscoveryOptions(
                      lane: DiscoveryLane.fresh,
                      onSwitch: (l) => selected = l,
                      onHide: () => hide = true)
                ]),
                body: DiscoveryFinish(
                    lane: DiscoveryLane.revisit,
                    onSwitch: (l) => selected = l,
                    onAdjust: () => adjust = true))));
        await t.pumpAndSettle();
        Finder label(BrowseText key) =>
            find.text(key.forLanguage(locale.languageCode));
        expect(label(BrowseText.empty), findsOneWidget);
        await t.ensureVisible(label(BrowseText.fresh));
        await t.tap(label(BrowseText.fresh));
        await t.pumpAndSettle();
        expect(selected, DiscoveryLane.fresh);
        await t.ensureVisible(label(BrowseText.adjust));
        await t.tap(label(BrowseText.adjust));
        await t.pumpAndSettle();
        expect(adjust, isTrue);
        await t.tap(find.byType(DiscoveryOptions));
        await t.pumpAndSettle();
        expect(label(BrowseText.hidden), findsOneWidget);
        await t.tap(label(BrowseText.pass));
        await t.pumpAndSettle();
        expect(hide, isTrue);
        expect(t.takeException(), isNull);
      });
    }
  }
}
