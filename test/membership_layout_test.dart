import 'package:silarah/l10n/member_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/services/subscription_service.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/calls/calling_rules.dart';
import 'package:silarah/features/calls/calls_hub.dart';
import 'package:silarah/features/calls/widgets/calling_guide_sheet.dart';
import 'package:silarah/features/home/screens/subscription_screen.dart';
import 'package:silarah/features/home/widgets/policy_reminder_sheet.dart';
import 'package:silarah/features/home/widgets/profile_quality_card.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/digits.dart';
import 'package:silarah/l10n/ui_copy.dart';

const _prices = DisplayPricing(
  monthlyPrice: '₹399',
  threeMonthPrice: '₹999',
  savingsPercent: 17,
  source: PricingSource.revenueCat,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() {
    AppColors.activate(SilarahThemeMode.ivoryEmerald);
    CallsHub.instance.rules.value = null;
  });

  for (final (i, locale) in AppLocalizations.supportedLocales.indexed) {
    testWidgets(
        'Premium plans, safety and call guide in ${locale.languageCode}',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final mode = SilarahThemeMode.values[i % SilarahThemeMode.values.length];
      AppColors.activate(mode);
      CallsHub.instance.rules.value = CallingRules.fromJson({
        'calls_enabled': true,
        'included_minutes': 45,
        'included_period_days': 28,
        'unanswered_call_limit': 4,
        'max_call_minutes': 60,
        'log_retention_months': 12,
      });
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String plan = 'monthly';
      String? action;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.forMode(mode),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: Scaffold(
            body: StatefulBuilder(
          builder: (context, setState) => SingleChildScrollView(
              child: Column(children: [
            TextButton(
                onPressed: () => PolicyReminderSheet.show(context),
                child: const Text('rules')),
            const CallingGuideButton(),
            ProfilePremiumInvite(
                freeMessaging: i.isEven, onTap: () => action = 'plans'),
            PremiumPlanCards(
              pricing: _prices,
              selectedPlan: plan,
              isSmallScreen: true,
              onSelect: (value) => setState(() => plan = value),
            ),
            PremiumIncludedFeatures(isFemale: i.isEven),
            ProfileMembershipStrip(
              detail: MemberCopy.complimentary(context),
              actionLabel:
                  AppLocalizations.of(context).referral_premiumFeaturesUnlocked,
              onTap: () => action = 'benefits',
            ),
          ])),
        )),
      ));
      await tester.pumpAndSettle();
      final context = tester.element(find.text('rules'));
      final l10n = AppLocalizations.of(context);
      expect(l10n.localeName, locale.languageCode);
      for (final key in [
        "A reminder about Silarah's rules",
        'Read Terms',
        'Read Privacy',
        'Read Guidelines',
        'I understand',
        'Plans',
        'Billed monthly',
        'Billed every 3 months',
        'How calling works',
        'Call minutes',
        'Got it',
        CallingRules.allowanceCopy,
      ]) {
        if (locale.languageCode != 'en') {
          expect(context.uiCopy(key), isNot(key), reason: '$locale — $key');
        }
      }
      await tester.tap(find.byType(ProfilePremiumInvite));
      expect(action, 'plans');
      await tester.tap(find.text('rules'));
      await tester.pumpAndSettle();
      final confirm = find.text(context.uiCopy('I understand'));
      expect(confirm.hitTestable(), findsOneWidget);
      final y = tester.getTopLeft(confirm).dy;
      for (final text in [
        l10n.rulesReminderPurpose,
        l10n.rulesReminderSafety,
        l10n.rulesReminderEnforcement,
        context.uiCopy('Read Terms'),
        context.uiCopy('Read Privacy'),
        context.uiCopy('Read Guidelines'),
      ]) {
        final link = find.text(text);
        await tester.ensureVisible(link);
        await tester.pumpAndSettle();
        expect(link.hitTestable(), findsOneWidget);
        expect(tester.getTopLeft(confirm).dy, y);
      }
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CallingGuideButton));
      await tester.pumpAndSettle();
      final done = find.text(context.uiCopy('Got it'));
      expect(done.hitTestable(), findsOneWidget);
      final rules = CallsHub.instance.rules.value!;
      for (final section in callingGuideSections.skip(1)) {
        final heading = find.text(context.uiCopy(section.title));
        await tester.ensureVisible(heading);
        await tester.pumpAndSettle();
        await tester.tap(heading);
        await tester.pumpAndSettle();
        expect(
            find.text(localizeDigits(
                guideLine(context, section.lines.last, rules),
                locale.languageCode)),
            findsOneWidget);
        expect(done.hitTestable(), findsOneWidget);
      }
      await tester.tap(done);
      await tester.pumpAndSettle();
      for (final id in ['threeMonth', 'monthly']) {
        final tile = find.byKey(ValueKey('premium-plan-$id'));
        await tester.ensureVisible(tile);
        await tester.pumpAndSettle();
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(plan, id);
      }
      final disclosure =
          context.uiCopyWith(CallingRules.allowanceCopy, rules.copyValues);
      expect(
          find.textContaining(localizeDigits(disclosure, locale.languageCode)),
          findsOneWidget);
      expect(disclosure, isNot(contains('{')));
      final benefits = find.text(l10n.referral_premiumFeaturesUnlocked);
      await tester.ensureVisible(benefits);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(benefits).maxLines, isNull);
      await tester.tap(benefits);
      expect(action, 'benefits');
      expect(tester.takeException(), isNull);
    });
  }
}
