import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/home/widgets/profile_quality_card.dart';
import 'package:silarah/features/home/screens/subscription_screen.dart';
import 'package:silarah/l10n/member_copy.dart';
import 'package:silarah/l10n/ui_copy.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => AppColors.activate(SilarahThemeMode.ivoryEmerald));

  for (final mode in SilarahThemeMode.values) {
    for (final locale in AppLocalizations.supportedLocales) {
      testWidgets('compact profile ${mode.name} ${locale.languageCode}',
          (t) async {
        t.view.physicalSize = const Size(320, 630);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        AppColors.activate(mode);
        int taps = 0;
        await t.pumpWidget(MaterialApp(
            theme: AppTheme.forMode(mode),
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.4)),
                child: child!),
            home: Scaffold(
                body: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Builder(
                        builder: (context) => Column(children: [
                              ProfileQualityCard(
                                  score: 83,
                                  nextStep: ProfileQualityStep.family,
                                  onNextStep: (_) => taps++,
                                  name: 'Sample',
                                  subtitle: 'Sample',
                                  avatar: const Icon(Icons.person_outline),
                                  membership: ProfileMembershipStrip(
                                      compact: true,
                                      detail: MemberCopy.complimentary(context),
                                      actionLabel: AppLocalizations.of(context)
                                          .referral_premiumRemainingHoursMinutes(
                                              2, 35),
                                      onTap: () => taps++)),
                              const SizedBox(height: 12),
                              ProfilePremiumInvite(onTap: () => taps++),
                            ]))))));
        await t.pumpAndSettle();
        expect(t.getSize(find.byType(ProfileMembershipStrip)).height,
            greaterThanOrEqualTo(48));
        expect(find.text('+10%'), findsNothing);
        final label = t
            .element(find.byType(ProfileQualityCard))
            .uiCopy('Profile quality');
        final paragraph = find.byWidgetPredicate((widget) =>
            widget is RichText && widget.text.toPlainText() == label);
        expect(paragraph, findsOneWidget);
        expect(t.renderObject<RenderParagraph>(paragraph).didExceedMaxLines,
            isFalse);
        expect(t.getSize(find.byType(ProfileMembershipStrip)).height,
            lessThan(165));
        for (final finder in [
          find.byType(ProfileMembershipStrip),
          find.byType(ProfilePremiumInvite)
        ]) {
          await t.ensureVisible(finder);
          await t.tap(finder);
          await t.pumpAndSettle();
        }
        expect(taps, 2);
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('review membership across themes with fictional dates',
      (t) async {
    final dir = Platform.environment['SILARAH_MEMBER_CAPTURE'];
    if (dir == null) return;
    await t.runAsync(() async {
      for (final family in ['Inter', 'PlayfairDisplay']) {
        await (FontLoader(family)
              ..addFont(rootBundle.load('assets/fonts/$family.ttf')))
            .load();
      }
      await (FontLoader('MaterialIcons')
            ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
          .load();
    });
    t.view.physicalSize = const Size(390, 820);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final mode in SilarahThemeMode.values) {
      AppColors.activate(mode);
      final capture = GlobalKey();
      await t.pumpWidget(MaterialApp(
          key: ValueKey(mode),
          theme: AppTheme.forMode(mode),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: RepaintBoundary(
              key: capture,
              child: Scaffold(
                  backgroundColor: AppColors.obsidianNight,
                  appBar: AppBar(
                      backgroundColor: Colors.transparent,
                      elevation: 0,
                      leading: Icon(Icons.arrow_back_ios_new_rounded,
                          size: 20, color: AppColors.pearlWhite)),
                  body: ComplimentaryPremiumView(
                      expiresAt: DateTime(2026, 12, 24, 19, 30),
                      isFemale: false,
                      onBackToProfile: () {})))));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$dir/${mode.name}.png')
            .writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }
  });
}
