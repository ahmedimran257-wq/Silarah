import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/l10n/day_pass_notice.dart';
import 'package:silarah/core/legal/legal_documents.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/home/widgets/play_update_banner.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = PlayUpdates.channel;
  final bridge =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  int? offered;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    offered = 51301;
    calls.clear();
    bridge.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      if (c.method == 'availablePlayUpdate') return offered;
      if (c.method == 'openPlayUpdate') return true;
      throw MissingPluginException();
    });
  });
  tearDown(() => bridge.setMockMethodCallHandler(channel, null));
  test('policies and prompt cover all supported locales', () {
    expect(LegalDocuments.version, '2.8.3');
    for (final locale in AppLocalizations.supportedLocales) {
      final code = locale.languageCode;
      expect(UpdateText.labels[code], hasLength(UpdateText.values.length));
      if (code != 'en') {
        final notice = passNotice[code]!;
        for (final number in ['₹15', '₹19', '24', '20', '30']) {
          expect(notice.body, contains(number));
        }
      }
    }
    for (final text in [
      LegalDocuments.refund.sections[6].body,
      File('site/refund-policy/index.html').readAsStringSync()
    ]) {
      expect(text, contains('A prepaid day pass ends automatically'));
      expect(text, contains('does not refund a separate minute pack'));
    }
    for (final text in [
      LegalDocuments.fromType('terms').sections[6].body,
      File('site/terms/index.html').readAsStringSync()
    ]) {
      expect(text, contains('₹15 prepaid day pass'));
      expect(
          text,
          contains(
              'Only these recurring Google Play subscriptions renew automatically'));
    }
  });
  Future<void> pump(WidgetTester tester,
      {bool visible = true, String code = 'en', Key? key}) async {
    await tester.pumpWidget(MaterialApp(
        key: key,
        locale: Locale(code),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: PlayUpdateBanner(visible: visible))));
    await tester.pumpAndSettle();
  }

  testWidgets('only the Play offer is shown, and the action is voluntary',
      (t) async {
    await pump(t);
    expect(find.text('Update'), findsOneWidget);
    expect(calls.map((x) => x.method), ['availablePlayUpdate']);
    await t.tap(find.text('Update'));
    await t.pumpAndSettle();
    expect(calls.last.method, 'openPlayUpdate');
    expect(calls.last.arguments, {'version': 51301});
    expect(find.text('Update'), findsNothing);
  });
  testWidgets('dismiss for 24 hours but allow settings and a later version',
      (t) async {
    await pump(t);
    await t.tap(find.byTooltip('Remind me tomorrow'));
    await t.pumpAndSettle();
    await pump(t, key: UniqueKey());
    expect(find.text('Update'), findsNothing);
    expect(await PlayUpdates.check(manual: true), 51301);
    offered = 51302;
    await pump(t, key: UniqueKey());
    expect(find.text('Update'), findsOneWidget);
    SharedPreferences.setMockInitialValues({'play_update_deferred': '51302/1'});
    await pump(t, key: UniqueKey());
    expect(find.text('Update'), findsOneWidget);
    expect(calls.where((e) => e.method == 'openPlayUpdate'), isEmpty);
  });
  testWidgets('no interruption for unknown, current, offline or hidden states',
      (t) async {
    await pump(t, visible: false);
    expect(find.text('Update'), findsNothing);
    for (final value in [null, 0, -1]) {
      offered = value;
      await pump(t, key: UniqueKey());
      expect(find.text('Update'), findsNothing);
    }
    bridge.setMockMethodCallHandler(
        channel, (c) async => throw PlatformException(code: 'offline'));
    await pump(t, key: UniqueKey());
    expect(find.text('Update'), findsNothing);
  });
  testWidgets('a delayed Play answer cannot interrupt a departed screen',
      (t) async {
    final result = Completer<int>();
    bridge.setMockMethodCallHandler(channel, (c) => result.future);
    await pump(t);
    await t.pumpWidget(const SizedBox.shrink());
    result.complete(51301);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
  testWidgets('manual check on current version stays inside the app',
      (t) async {
    offered = 0;
    await pump(t);
    calls.clear();
    final context = t.element(find.byType(PlayUpdateBanner));
    await PlayUpdates.open(context);
    await t.pumpAndSettle();
    expect(find.text('You’re up to date'), findsOneWidget);
    expect(calls.map((c) => c.method), ['availablePlayUpdate']);
  });
  testWidgets('failed update flow falls back to the exact Play listing',
      (t) async {
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final targets = <String>[];
    bridge.setMockMethodCallHandler(launcher, (c) async {
      expect(c.method, 'launch');
      final url = c.arguments['url'] as String;
      targets.add(url);
      return url.startsWith('https:');
    });
    addTearDown(() => bridge.setMockMethodCallHandler(launcher, null));
    bridge.setMockMethodCallHandler(channel, (c) async {
      if (c.method == 'availablePlayUpdate') return offered;
      throw PlatformException(code: 'play_flow_unavailable');
    });
    await pump(t);
    expect(targets, isEmpty);
    await t.tap(find.text('Update'));
    await t.pumpAndSettle();
    expect(targets, [
      'market://details?id=com.silarah.app',
      'https://play.google.com/store/apps/details?id=com.silarah.app',
    ]);
    expect(t.takeException(), isNull);
  });
  testWidgets('repeated taps never start two Play update flows', (t) async {
    final answer = Completer<bool>();
    bridge.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      if (c.method == 'availablePlayUpdate') return offered;
      return answer.future;
    });
    await pump(t);
    await t.tap(find.text('Update'));
    await t.tap(find.text('Update'));
    await t.pump();
    expect(calls.where((c) => c.method == 'openPlayUpdate'), hasLength(1));
    answer.complete(true);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'temporary store failure retries in the foreground without a restart',
      (t) async {
    offered = null;
    await pump(t);
    offered = 51600;
    await t.pump(const Duration(seconds: 11));
    expect(find.text('Update'), findsNothing);
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(find.text('Update'), findsOneWidget);
    expect(calls, hasLength(2));
  });

  testWidgets('returning from Play rechecks even after a recent current result',
      (t) async {
    offered = 0;
    await pump(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump(const Duration(minutes: 16));
    expect(calls, hasLength(1));
    offered = 51600;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('Update'), findsOneWidget);
    expect(calls, hasLength(2));
    offered = null;
    await t.pump(const Duration(minutes: 15));
    await t.pumpAndSettle();
    expect(find.text('Update'), findsOneWidget,
        reason: 'a temporary failure cannot erase an offer');
  });

  testWidgets('hidden coaching UI waits, then checks when visible', (t) async {
    await pump(t, visible: false);
    expect(calls, isEmpty);
    await pump(t);
    expect(find.text('Update'), findsOneWidget);
    expect(calls, hasLength(1));
  });

  testWidgets(
      'cancelling Play does not hide the offer for the day or open a second UI',
      (t) async {
    bridge.setMockMethodCallHandler(
        channel, (c) async => c.method == 'availablePlayUpdate' ? 51600 : null);
    await pump(t);
    await t.tap(find.text('Update'));
    await t.pumpAndSettle();
    expect(find.text('Update'), findsOneWidget);
    expect(await PlayUpdates.check(), 51600);
    await t.tap(find.byTooltip('Remind me tomorrow'));
    await t.pumpAndSettle();
    expect(await PlayUpdates.check(), isNull);
  });

  testWidgets('a late Play response cannot undo a dismissal', (t) async {
    await pump(t);
    final result = Completer<int>();
    bridge.setMockMethodCallHandler(channel, (_) => result.future);
    await t.pump(const Duration(minutes: 15));
    await t.tap(find.byTooltip('Remind me tomorrow'));
    await t.pump();
    result.complete(51301);
    await t.pumpAndSettle();
    expect(find.text('Update'), findsNothing);
  });

  testWidgets('prompt fits all languages, themes and larger text', (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final mode in SilarahThemeMode.values) {
      AppColors.activate(mode);
      for (final locale in AppLocalizations.supportedLocales) {
        await t.pumpWidget(MaterialApp(
            key: UniqueKey(),
            locale: locale,
            theme: AppTheme.forMode(mode),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx)
                    .copyWith(textScaler: const TextScaler.linear(1.6)),
                child: child!),
            home: const Scaffold(body: PlayUpdateBanner())));
        await t.pumpAndSettle();
        expect(find.text(UpdateText.labels[locale.languageCode]![1]),
            findsOneWidget);
        expect(t.takeException(), isNull);
      }
    }
  });
}
