// Run with flutter test tool/capture_member_tour_test.dart on the Windows
// artwork workstation. Outputs are local PNGs. No app login or network.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/models/onboarding_data.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/pilot/match_tools.dart';
import 'package:silarah/features/pilot/profile_tools.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

const _examples = {
  'en': (
    name: 'Amina',
    city: 'Hyderabad',
    profession: 'Teacher',
    degree: 'MSc Mathematics',
    phrases: [
      'kindness and faith',
      'reading with my nieces',
      'a thoughtful partner'
    ]
  ),
  'hi': (
    name: 'आमिना',
    city: 'हैदराबाद',
    profession: 'शिक्षिका',
    degree: 'गणित में एमएससी',
    phrases: ['ईमान और नरमी', 'किताबें पढ़ना', 'एक समझदार साथी की']
  ),
  'ur': (
    name: 'آمنہ',
    city: 'حیدرآباد',
    profession: 'استاد',
    degree: 'ریاضی میں ایم ایس سی',
    phrases: ['ایمان اور نرمی', 'کتابیں پڑھنا', 'ایک سمجھدار ساتھی کی']
  ),
};

Future<void> _fonts() async {
  for (final f in ['Inter', 'PlayfairDisplay']) {
    await (FontLoader(f)..addFont(rootBundle.load('assets/fonts/$f.ttf')))
        .load();
  }
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
  for (final entry
      in {'Devanagari': 'Nirmala.ttc', 'Urdu': 'tahoma.ttf'}.entries) {
    final bytes =
        await File('${Platform.environment['WINDIR']}/Fonts/${entry.value}')
            .readAsBytes();
    await (FontLoader(entry.key)
          ..addFont(Future.value(ByteData.sublistView(bytes))))
        .load();
  }
}

void main() {
  testWidgets('Capture localized member tour using only fictional data',
      (t) async {
    await t.runAsync(_fonts);
    final output = Directory('build/qa/tour')..createSync(recursive: true);
    t.view.physicalSize = const Size(400, 852);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const mode = SilarahThemeMode.ivoryEmerald;
    AppColors.activate(mode);
    for (final locale in _examples.entries) {
      final code = locale.key;
      final profile = locale.value;
      final fallback =
          switch (code) { 'ur' => 'Urdu', 'hi' => 'Devanagari', _ => 'Inter' };
      // The headless engine lacks Android's system font fallback. Supply it
      // for the explicit component styles too, including app bars and chips.
      final base = AppTheme.forMode(mode);
      TextStyle? font(TextStyle? style) => style?.copyWith(
            fontFamilyFallback: [fallback],
            letterSpacing: code == 'en' ? style.letterSpacing : 0,
          );
      final buttons = base.textButtonTheme.style!;
      final theme = base.copyWith(
        textTheme: base.textTheme.apply(fontFamilyFallback: [fallback]),
        appBarTheme: base.appBarTheme
            .copyWith(titleTextStyle: font(base.appBarTheme.titleTextStyle)),
        chipTheme: base.chipTheme.copyWith(
            labelStyle: font(base.chipTheme.labelStyle),
            secondaryLabelStyle: font(base.chipTheme.secondaryLabelStyle)),
        dialogTheme: base.dialogTheme.copyWith(
            titleTextStyle: font(base.dialogTheme.titleTextStyle),
            contentTextStyle: font(base.dialogTheme.contentTextStyle)),
        textButtonTheme: TextButtonThemeData(
            style: buttons.copyWith(
                textStyle: WidgetStateProperty.resolveWith(
                    (states) => font(buttons.textStyle?.resolve(states))))),
      );
      for (final screen in ['questions', 'introduction', 'bio', 'biodata']) {
        final boundary = GlobalKey();
        final page = switch (screen) {
          'biodata' => BiodataSheet(
              data: OnboardingData(
                  firstName: profile.name,
                  cityName: profile.city,
                  dateOfBirth: DateTime(DateTime.now().year - 27, 1, 1),
                  educationLabel: profile.degree,
                  profession: profile.profession)),
          'bio' => const BioHelper(),
          _ => MatchTools(
              pair: 'illustration',
              name: profile.name,
              request: (_) async => <String, dynamic>{
                    'answers': List.generate(
                        8,
                        (i) => <String, dynamic>{
                              'mine': i == 7 ? 2 : null,
                              'other': null,
                              'shared': false
                            }),
                    'first': true,
                    'intro': screen == 'introduction'
                        ? {
                            'lines': [3, 4, 5],
                            'canSend': false,
                            'until': '2026-12-24T19:30:00'
                          }
                        : null
                  })
        };
        await t.pumpWidget(MaterialApp(
            key: UniqueKey(),
            locale: Locale(code),
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: RepaintBoundary(
                key: boundary,
                child: Scaffold(
                    body: Navigator(
                        onGenerateRoute: (_) => MaterialPageRoute<void>(
                            builder: (_) => const SizedBox.shrink()),
                        onGenerateInitialRoutes: (nav, initial) => [
                              MaterialPageRoute<void>(
                                  builder: (_) => const SizedBox.shrink()),
                              MaterialPageRoute<void>(builder: (_) => page)
                            ])))));
        await t.pumpAndSettle();
        if (screen == 'biodata') {
          for (final i in [0, 2, 4]) {
            await t.tap(find.byType(CheckboxListTile).at(i));
            await t.pumpAndSettle();
          }
        }
        if (screen == 'bio') {
          for (final item in profile.phrases.indexed) {
            await t.enterText(find.byType(TextField).at(item.$1), item.$2);
          }
          FocusManager.instance.primaryFocus?.unfocus();
          await t.pumpAndSettle();
        }
        expect(t.takeException(), isNull);
        final layer = boundary.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        await t.runAsync(() async {
          final image = await layer.toImage(pixelRatio: 1.6);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('${output.path}/$code-$screen.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
