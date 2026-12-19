import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/pilot/search_alerts.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/member_copy.dart';

void main() {
  const first = <String, dynamic>{
    'state_name': 'Kerala',
    'age_min': 24,
    'age_max': 32
  };
  const second = <String, dynamic>{
    'age_min': 26,
    'city_id': '456',
    'old_version_key': true
  };
  const rows = [
    {'filters': first, 'new': false},
    {'filters': second, 'new': true}
  ];
  test(
      'a fresh installation and changed presets never lose the original alert payload',
      () async {
    final server = [...rows];
    final calls = <Map<String, dynamic>>[];
    SearchAlerts device() => SearchAlerts(
        account: () => 'member',
        request: (p) async {
          calls.add(p);
          if (p['p_filters'] == null) return server;
          expect(p['p_enable'], false);
          server.removeWhere(
              (e) => alertKey(e['filters'] as Map) == alertKey(p['p_filters']));
          return {'enabled': false, 'new': false};
        });
    final before = device();
    await before.refresh();
    expect(before.unmatched([first, first]), [second]);
    expect(
        before.unmatched([
          {...first, 'age_max': 33}
        ]),
        hasLength(2));
    expect(before.unmatched([first, second]), isEmpty);
    final after = device();
    await after.refresh();
    final other = after.unmatched([]);
    expect(other, hasLength(2));
    final selected = other.singleWhere((m) => m['city_id'] == '456');
    await after.change(selected, false);
    expect(calls.last, {'p_filters': second, 'p_enable': false});
    expect(after.unmatched([]), [first]);
    await before.refresh();
    expect(before.unmatched([first]), isEmpty);
    expect(server, hasLength(1));
  });
  test('a rejected or failed removal remains visible for retry', () async {
    var offline = false;
    final alerts = SearchAlerts(
        account: () => 'one',
        request: (p) async {
          if (p['p_filters'] == null) return rows;
          if (offline) throw StateError('offline');
          return {'enabled': true};
        });
    await alerts.refresh();
    for (final lostConnection in [false, true]) {
      offline = lostConnection;
      await expectLater(alerts.change(second, false), throwsStateError);
      expect(alerts.unmatched([first]), [second]);
    }
  });
  test('late read cannot restore a removed alert or cross accounts', () async {
    var owner = 'first';
    final lateRead = Completer<List>();
    var reads = 0;
    final inbox = SearchAlerts(
        account: () => owner,
        request: (p) async {
          if (p['p_filters'] != null) return {'enabled': false};
          if (++reads == 1) return rows;
          return lateRead.future;
        });
    await inbox.refresh();
    final pending = inbox.refresh();
    await inbox.change(first, false);
    lateRead.complete(rows);
    await pending;
    expect(inbox.unmatched([]), [second]);
    owner = 'second';
    expect(inbox.ready, isFalse);
    expect(inbox.unmatched([]), isEmpty);
    await expectLater(inbox.change(second, false), throwsStateError);
  });
  test('switching accounts during refresh does not display old data', () async {
    String? owner = 'first';
    final delayed = Completer<List>();
    final inbox =
        SearchAlerts(account: () => owner, request: (_) => delayed.future);
    final read = inbox.refresh();
    owner = 'other';
    delayed.complete(rows);
    await read;
    expect(inbox.ready, isFalse);
    owner = null;
    await inbox.refresh();
    expect(inbox.unmatched([]), isEmpty);
  });
  for (final locale in AppLocalizations.supportedLocales) {
    for (final theme in SilarahThemeMode.values) {
      testWidgets(
          'stop or cancel an alert in ${locale.languageCode} ${theme.name}',
          (t) async {
        t.view.physicalSize = const Size(320, 640);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        AppColors.activate(theme);
        addTearDown(() => AppColors.activate(SilarahThemeMode.ivoryEmerald));
        final removed = <Map<String, dynamic>>[];
        await t.pumpWidget(MaterialApp(
            locale: locale,
            theme: AppTheme.forMode(theme),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx)
                    .copyWith(textScaler: const TextScaler.linear(1.45)),
                child: child!),
            home: Scaffold(
                body: SingleChildScrollView(
                    child: OtherSearchAlerts(
              alerts: const [first, second],
              describe: (f) =>
                  f['state_name']?.toString() ?? 'Hyderabad · Telangana',
              onDisable: (f) async => removed.add(f),
            )))));
        await t.pumpAndSettle();
        final off = MemberCopy.turnOff.forLanguage(locale.languageCode);
        final action = find.text(off).last;
        expect(
            find.text(MemberCopy.otherAlerts.forLanguage(locale.languageCode)),
            findsOneWidget);
        await t.ensureVisible(action);
        await t.tap(action);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(removed, isEmpty);
        await t.tap(action);
        await t.pumpAndSettle();
        final confirm = find.descendant(
            of: find.byType(FilledButton), matching: find.text(off));
        await t.ensureVisible(confirm);
        await t.tap(confirm);
        await t.pumpAndSettle();
        expect(removed, [second]);
        expect(t.takeException(), isNull);
      });
    }
  }
}
