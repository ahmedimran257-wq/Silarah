import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/chat/chat_message_page.dart';
import 'package:silarah/core/cubits/chat/chat_state.dart';
import 'package:silarah/core/models/onboarding_data.dart';
import 'package:silarah/features/pilot/match_tools.dart';
import 'package:silarah/features/pilot/pilot_copy.dart';
import 'package:silarah/features/pilot/profile_tools.dart';
import 'package:silarah/features/pilot/search_alerts.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

Widget app(Widget page, {String lang = 'en', bool dark = false}) => MaterialApp(
    locale: Locale(lang),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
    home: page);

Map<String, dynamic> example({bool intro = false}) => {
      'answers': List.generate(
          8,
          (i) =>
              <String, dynamic>{'mine': null, 'other': null, 'shared': false}),
      'first': true,
      'intro':
          intro ? {'lines': <int>[], 'canSend': true, 'until': null} : null,
    };

void main() {
  test('Member tools require the matching backend, build and opt-in', () {
    expect(pilotEnabled, false);
    const stage = 'example-staging';
    const live = 'example-release';
    final stagingRef = stage.replaceAll('-', '').padRight(20, 'a');
    final releaseRef = live.replaceAll('-', '').padRight(20, 'b');
    final stagingUrl = 'https://$stagingRef.supabase.co';
    final releaseUrl = 'https://$releaseRef.supabase.co';
    for (final url in [
      stagingUrl,
      releaseUrl,
      '$releaseUrl.example.org',
      releaseUrl.replaceFirst('https:', 'http:'),
      '$releaseUrl/',
      '',
    ]) {
      for (var flags = 0; flags < 32; flags++) {
        final release = flags & 1 != 0;
        final stageFlag = flags & 2 != 0;
        final releaseFlag = flags & 4 != 0;
        final stageConfigured = flags & 8 != 0;
        final releaseConfigured = flags & 16 != 0;
        final validStage = !release &&
            stageFlag &&
            !releaseFlag &&
            stageConfigured &&
            !releaseConfigured &&
            url == stagingUrl;
        final validRelease = release &&
            releaseFlag &&
            !stageFlag &&
            releaseConfigured &&
            !stageConfigured &&
            url == releaseUrl;
        expect(
          memberToolsEnabled(
              url: url,
              stagingRef: stageConfigured ? stagingRef : '',
              releaseRef: releaseConfigured ? releaseRef : '',
              release: release,
              stagingOptIn: stageFlag,
              releaseOptIn: releaseFlag),
          validStage || validRelease,
          reason: 'build flags $flags, endpoint $url',
        );
      }
    }
  });
  test('All app languages covered without a missing code', () {
    expect(pilotStrings.keys.toSet(),
        AppLocalizations.supportedLocales.map((l) => l.languageCode).toSet());
    for (final row in pilotStrings.values) {
      expect(row.length, PilotText.values.length);
      expect(row.every((s) => s.trim().isNotEmpty), true);
    }
  });
  test('Account and approval previews never confuse a match with a grant', () {
    for (final a in PhotoAudience.values) {
      expect(photoVisibleTo('public', a), true);
    }
    expect(PhotoAudience.values.map((v) => photoVisibleTo('request_only', v)),
        [true, false, false, true]);
    expect(PhotoAudience.values.map((v) => photoVisibleTo('mutual_only', v)),
        [true, false, true, true]);
    expect(photoVisibleTo('unknown', PhotoAudience.visitor), false);
  });
  test('Editing requires sender, timely status and a real server ID', () {
    final at = DateTime.utc(2026);
    ChatMessage message(
            {bool guardian = false,
            bool self = true,
            DateTime? edited,
            String id = 'server',
            String text = 'old'}) =>
        ChatMessage(
            id: id,
            text: text,
            sentAt: at,
            isMe: self,
            sentByGuardian: guardian,
            editedAt: edited);
    expect(
        message().editableAt(at.add(const Duration(minutes: 14, seconds: 59))),
        true);
    expect(message().editableAt(at.add(const Duration(minutes: 15))), false);
    final almost = at.add(const Duration(minutes: 14, seconds: 59));
    final changed = message(edited: almost);
    expect(changed.editableAt(almost.add(const Duration(milliseconds: 999))),
        isTrue);
    expect(changed.editableAt(at.add(const Duration(minutes: 15))), isFalse);
    expect(
        changed.editWindowExpired(at.add(const Duration(minutes: 15))), isTrue);
    expect(
        changed.editableAt(at.subtract(const Duration(seconds: 1))), isFalse);
    expect(message(self: false).editableAt(at), false);
    expect(message(guardian: true).editableAt(at), false);
    expect(message(id: 'local_123').editableAt(at), false);
    expect(
        message().copyWith(status: MessageStatus.failed).editableAt(at), false);
    final latest =
        message(text: 'new', edited: at.add(const Duration(minutes: 1)));
    expect(mergeChatMessagesById([latest], [message()]).single.text, 'new');
    expect(
        mergeChatMessagesById([latest], [message(text: '[Removed by Silarah]')])
            .single
            .text,
        '[Removed by Silarah]');
    expect(
        latest.copyWith(status: MessageStatus.read).editedAt, latest.editedAt);
  });
  test('Saved search keys are stable across database key ordering', () {
    expect(alertKey({'age_min': 23, 'state_name': 'Kerala'}),
        alertKey({'state_name': 'Kerala', 'age_min': 23}));
    expect(alertKey({'age_min': 23}), isNot(alertKey({'age_min': 24})));
  });
  testWidgets('Draft bio is editable text and contact details disable submit',
      (t) async {
    await t.pumpWidget(app(const Scaffold(body: BioHelper())));
    for (final (i, v)
        in ['kindness', 'reading', 'a supportive partner'].indexed) {
      await t.enterText(find.byType(TextField).at(i), v);
    }
    await t.pump();
    expect(
        find.text(
            'I value kindness. I enjoy reading. I hope to find a supportive partner.'),
        findsOneWidget);
    expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
    await t.enterText(find.byType(TextField).first, 'test@example.invalid');
    await t.pump();
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
  });
  testWidgets('Android receives only explicitly selected biodata fields',
      (t) async {
    const channel = MethodChannel('com.silarah.app/family_print');
    MethodCall? request;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      request = call;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await t.pumpWidget(app(const BiodataSheet(
        data: OnboardingData(
            firstName: 'Sample',
            lastName: 'Private',
            cityName: 'Pune',
            bio: 'test@example.invalid'))));
    expect(find.textContaining('Private'), findsNothing);
    expect(find.textContaining('test@example'), findsNothing);
    expect(request, isNull);
    await t.tap(find.text('Sample'));
    await t.pumpAndSettle();
    await t.tap(find.text('Print or save PDF'));
    await t.pumpAndSettle();
    expect(request?.method, 'print');
    expect(request?.arguments, ['Family biodata', 'Name', 'Sample']);
  });
  testWidgets(
      'Question selection is private first. Sharing requires another action',
      (t) async {
    final reply = example();
    final calls = <Map<String, dynamic>>[];
    await t.pumpWidget(app(MatchTools(
        pair: 'qa',
        name: 'Sample',
        request: (p) async {
          calls.add(p);
          if (p['p_action'] == 'save') {
            reply['answers'][p['p_topic']] = {
              'mine': p['p_choice'],
              'shared': p['p_shared'],
              'other': null
            };
          }
          return reply;
        })));
    await t.pumpAndSettle();
    await t.tap(find.text('Ready now'));
    await t.pumpAndSettle();
    expect(calls.last['p_topic'], 7);
    expect(calls.last['p_shared'], false);
    await t.tap(find.text('Share my answer'));
    await t.pumpAndSettle();
    expect(calls.last['p_shared'], true);
    await t.tap(find.text('Withdraw'));
    await t.pumpAndSettle();
    expect(calls.last['p_shared'], false);
  });
  testWidgets(
      'Introduction waits for confirmation and cannot send arbitrary text',
      (t) async {
    final calls = <Map<String, dynamic>>[];
    await t.pumpWidget(app(MatchTools(
        pair: 'qa',
        name: 'Sample',
        request: (p) async {
          calls.add(p);
          return example(intro: true);
        })));
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await t.tap(find.byType(OutlinedButton).first);
    await t.pumpAndSettle();
    expect(calls.length, 1);
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    expect(calls.last['p_action'], 'say');
    expect(calls.last['p_turn'], 0);
    expect(calls.last['p_choice'], 0);
  });
  for (final lang in pilotStrings.keys) {
    for (final dark in [false, true]) {
      testWidgets('Compact $lang theme dark=$dark, audience and introductions',
          (t) async {
        t.view.physicalSize = const Size(340, 720);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        await t.pumpWidget(app(
            Scaffold(
                body: ListView(children: [
              AudienceSelector(
                  viewer: PhotoAudience.visitor,
                  onChange: (_) {},
                  privacy: 'request_only'),
              AlertBell(
                  name: 'Pune', enabled: true, fresh: true, onToggle: () {}),
            ])),
            lang: lang,
            dark: dark));
        await t.pumpAndSettle();
        expect(find.byType(ChoiceChip), findsNWidgets(4));
        expect(t.takeException(), isNull);
        await t.pumpWidget(app(
            MatchTools(
                pair: 'qa',
                name: 'Sample',
                request: (p) async => example(intro: true)),
            lang: lang,
            dark: dark));
        await t.pumpAndSettle();
        expect(find.text(PilotText.intro.forLanguage(lang)), findsOneWidget);
        await t.drag(find.byType(ListView), const Offset(0, -740));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      });
    }
  }
}
