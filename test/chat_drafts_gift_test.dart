import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/chat/chat_drafts.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/home/screens/chat_screen.dart';
import 'package:silarah/features/home/screens/subscription_screen.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/member_copy.dart';
import 'package:silarah/l10n/india_pilot.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test('restores exact text only for the original account and pair', () async {
    final a = ChatDrafts();
    await a.open('me');
    const text = '  hello\nالسلام علیکم 🌙  ';
    a.save('me', 'alpha', text);
    a.save('me', 'beta', 'second');
    await a.flush();
    a.dispose();
    final b = ChatDrafts();
    addTearDown(b.dispose);
    await b.open('me');
    expect(b.read('me', 'alpha'), text);
    expect(b.read('me', 'beta'), 'second');
    expect(b.read('other', 'alpha'), isNull);
    b.save('me', 'alpha', '  ');
    expect(b.has('alpha'), isFalse);
    b.discard('beta');
    await b.flush();
    final c = ChatDrafts();
    addTearDown(c.dispose);
    await c.open('me');
    expect(c.has('alpha') || c.has('beta'), isFalse);
  });
  test(
      'logout beats pending writes and rejects callbacks from the previous owner',
      () async {
    final a = ChatDrafts();
    addTearDown(a.dispose);
    await a.open('alice');
    a.save('alice', 'alpha', 'a');
    final oldWrite = a.flush();
    a.save('alice', 'alpha', 'b');
    a.signOut();
    await oldWrite;
    await a.open('bob');
    a.save('alice', 'alpha', 'late');
    expect(a.has('alpha'), isFalse);
    await a.open('alice');
    expect(a.has('alpha'), isFalse);
  });
  test('a cleared send cannot reappear or remove the next draft', () async {
    final a = ChatDrafts();
    addTearDown(a.dispose);
    await a.open('me');
    a.save('me', 'one', 'ready');
    final save = a.flush();
    a.save('me', 'one', '');
    a.save('me', 'one', 'new');
    await save;
    await a.flush();
    final b = ChatDrafts();
    addTearDown(b.dispose);
    await b.open('me');
    expect(b.read('me', 'one'), 'new');
  });
  test('each app language has draft, gift and edit labels', () {
    expect(
        memberCopy.keys,
        unorderedEquals(
            AppLocalizations.supportedLocales.map((l) => l.languageCode)));
    for (final code in memberCopy.keys) {
      expect(memberCopy[code]!.length, MemberCopy.values.length);
      for (final key in MemberCopy.values) {
        expect(key.forLanguage(code).trim(), isNotEmpty);
        if (code != 'en') {
          expect(key.forLanguage(code), isNot(key.forLanguage('en')));
        }
      }
      if (code != 'en') {
        expect(PilotText.edited.forLanguage(code), isNot('Edited'));
      }
    }
  });
  for (final locale in AppLocalizations.supportedLocales) {
    for (final mode in SilarahThemeMode.values) {
      testWidgets('gift and edited detail ${locale.languageCode} ${mode.name}',
          (t) async {
        t.view.physicalSize = const Size(320, 600);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        AppColors.activate(mode);
        addTearDown(() => AppColors.activate(SilarahThemeMode.ivoryEmerald));
        var back = false;
        await t.pumpWidget(MaterialApp(
            theme: AppTheme.forMode(mode),
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.35)),
                child: child!),
            home: Scaffold(
                body: Column(children: [
              const EditedMessageDetails(time: '12:45'),
              Expanded(
                  child: ComplimentaryPremiumView(
                      expiresAt: DateTime.now().add(const Duration(hours: 25)),
                      isFemale: mode == SilarahThemeMode.oled,
                      onBackToProfile: () => back = true)),
            ]))));
        await t.pumpAndSettle();
        expect(find.text(PilotText.edited.forLanguage(locale.languageCode)),
            findsOneWidget);
        expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
        expect(
            find.text(
                MemberCopy.complimentary.forLanguage(locale.languageCode)),
            findsOneWidget);
        expect(find.textContaining('Test Premium'), findsNothing);
        final summary = find.byKey(const ValueKey('gift-summary'));
        final surface =
            t.widget<DecoratedBox>(summary).decoration as BoxDecoration;
        expect(surface.color, AppColors.surfaceGlass);
        expect(t.getSize(summary).height, lessThan(240));
        expect(find.text(MemberCopy.noCharge.forLanguage(locale.languageCode)),
            findsOneWidget);
        await t.ensureVisible(find.byType(TextButton));
        await t.tap(find.byType(TextButton));
        await t.pumpAndSettle();
        expect(back, isTrue);
        expect(t.takeException(), isNull);
      });
    }
  }
}
