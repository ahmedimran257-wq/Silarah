import 'dart:io';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/models/interest_note.dart';
import 'package:silarah/features/home/widgets/interest_note_sheet.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/ui_copy.dart';

void main() {
  test('only the exact four canonical values are supported on both ends', () {
    final sql = File('supabase/migrations/370_preset_interest_notes.sql')
        .readAsStringSync();
    final approved = RegExp(r"^    '([^']+)'[,]?$", multiLine: true)
        .allMatches(sql.replaceAll('\r', ''))
        .map((m) => m[1])
        .toList();
    expect(approved, InterestNote.values.map((n) => n.wire).toList());
    expect(approved.toSet(), hasLength(4));
    expect(AppLocalizations.supportedLocales, hasLength(10));
    for (final option in InterestNote.values) {
      expect(option.wire.length, lessThanOrEqualTo(150));
      expect(InterestNote.fromWire(option.wire), option);
      for (final extra in [
        ' ',
        '\u200b',
        '@example',
        '۹۰۰۰۰۰۰۰۰۰',
        'wa.me',
        '\n'
      ]) {
        expect(InterestNote.fromWire(option.wire + extra), isNull);
      }
    }
    expect(InterestNote.fromWire(null), isNull);
    expect(InterestNote.fromWire('legacy note'), isNull);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    for (final palette in SilarahThemeMode.values) {
      final mode = palette.isDark ? Brightness.dark : Brightness.light;
      testWidgets(
          'preset notes ${locale.languageCode} ${palette.name} on small screens',
          (tester) async {
        final previous = AppColors.active.mode;
        AppColors.activate(palette);
        addTearDown(() => AppColors.activate(previous));
        tester.view.physicalSize = const Size(320, 540);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        String? result;
        late AppLocalizations strings;
        await tester.pumpWidget(MaterialApp(
            theme: ThemeData(brightness: mode),
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Builder(builder: (context) {
              strings = AppLocalizations.of(context);
              return Scaffold(
                  body: Center(
                      child: TextButton(
                          onPressed: () async {
                            result = await showInterestNoteSheet(context,
                                firstName: 'Test');
                          },
                          child: const Text('Open'))));
            }),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    textScaler:
                        TextScaler.linear(mode == Brightness.light ? 1.6 : 1)),
                child: child!)));
        Future<void> open() async {
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          expect(find.byType(EditableText), findsNothing);
          expect(tester.takeException(), isNull);
        }

        Future<void> tap<T>(T key) async {
          final target = find.byKey(ValueKey(key));
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        await open();
        expect(
            tester
                .widget<FilledButton>(
                    find.byKey(const ValueKey('confirm-note')))
                .onPressed,
            isNull);
        final labels = InterestNote.values.map((n) => n.label(strings)).toSet();
        expect(labels, hasLength(4));
        for (final text in [
          'Send with Note',
          'Send without note',
          'Send interest to {name}'
        ]) {
          expect(UiCopy.hasTranslation(locale.languageCode, text), isTrue);
        }
        for (final option in InterestNote.values) {
          final text = option.label(strings);
          expect(text, isNotEmpty);
          expect(text == option.wire, locale.languageCode == 'en');
          expect(find.text(text), findsOneWidget);
          await tap(option);
          expect(result, isNull);
        }
        await tap('confirm-note');
        expect(result, InterestNote.families.wire);
        expect(InterestNote.fromWire(result)!.label(strings),
            strings.interestNoteFamilies);
        await open();
        await tap(InterestNote.greeting);
        await tap('skip-note');
        expect(result, '');
        await open();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(result, isNull);
      });
    }
  }
}
