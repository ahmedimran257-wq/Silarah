import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/subscription/subscription_state.dart';
import 'package:silarah/core/services/subscription_service.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/calls/calling_rules.dart';
import 'package:silarah/features/calls/calls_hub.dart';
import 'package:silarah/features/home/screens/subscription_screen.dart';
import 'package:silarah/l10n/day_pass_copy.dart';
import 'package:silarah/l10n/digits.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/ui_copy.dart';

const _prices = DisplayPricing(
  dayPassPrice: '₹15',
  monthlyPrice: '₹299',
  threeMonthPrice: '₹749',
  savingsPercent: 16,
  source: PricingSource.revenueCat,
);

StoreProduct _fixture(
    {String sku = DayPass.sku,
    bool prepaid = true,
    String base = DayPass.basePlan,
    String period = 'P1D',
    String currency = 'INR',
    int micros = 15000000,
    RecurrenceMode mode = RecurrenceMode.nonRecurring}) {
  final duration = Period(PeriodUnit.day, 1, period);
  final phase =
      PricingPhase(duration, mode, 1, Price('₹15', micros, currency), null);
  final opt = SubscriptionOption(base, sku, DayPass.product, [phase], const [],
      true, duration, prepaid, phase, null, null, null, null);
  return StoreProduct(sku, 'Day', 'Day', 15, '₹15', currency,
      subscriptionOptions: [opt]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() {
    CallsHub.instance.rules.value = null;
    AppColors.activate(SilarahThemeMode.ivoryEmerald);
  });

  test('Play opts into prepaid products without changing other stores', () {
    for (final prefix in ['goog_', 'appl_', 'test_']) {
      final config = SubscriptionService.storeConfiguration(prefix);
      expect(config.apiKey, prefix);
      expect(
          config.pendingTransactionsForPrepaidPlansEnabled, prefix == 'goog_');
    }
    expect(
      classifySubscriptionPurchaseError(PurchasesErrorCode.paymentPendingError),
      SubscriptionPurchaseOutcome.pending,
    );
  });

  test('exact India prepaid option only, never the separate call pack', () {
    final pass = _fixture();
    expect(
        DayPass.option([pass], 'IN'), same(pass.subscriptionOptions!.single));
    expect(DayPass.option([pass], null), isNull);
    expect(DayPass.option([pass], 'CA'), isNull);
    for (final item in [
      _fixture(sku: 'silarah_calls_20'),
      _fixture(prepaid: false),
      _fixture(mode: RecurrenceMode.infiniteRecurring),
      _fixture(base: 'monthly'),
      _fixture(period: 'P1M'),
      _fixture(currency: 'USD'),
      _fixture(micros: 19000000),
      _fixture(micros: 29000000)
    ]) {
      expect(DayPass.option([item], 'IN'), isNull);
    }
    expect(PlanSwitch.planOf(DayPass.sku), SubscriptionPlan.dayPass);
    expect(PlanSwitch.planOf(DayPass.product), SubscriptionPlan.dayPass);
    expect(PlanSwitch.planOf('silarah_day_pass:monthly'), isNull);
    expect(PlanSwitch.planOf('silarah_calls_20'), isNull);
    expect(
        const DisplayPricing(
                monthlyPrice: '₹299',
                threeMonthPrice: '₹749',
                savingsPercent: 16,
                source: PricingSource.preview)
            .isAvailable,
        isFalse);
  });

  test('server day pass grants paid features only up to the deadline', () {
    final now = DateTime.now();
    final active = SubscriptionState(
        status: SubscriptionStatus.active,
        source: PremiumEntitlementSource.fromServer('day_pass'),
        expiresAt: now.add(const Duration(hours: 1)),
        willRenew: false,
        paidPlan: SubscriptionPlan.dayPass);
    expect(active.hasPaidPremium, isTrue);
    expect(active.canMessage('male'), isTrue);
    expect(active.canBoostProfile('male'), isTrue);
    expect(active.canSeeFullViewersList('female'), isTrue);
    expect(
        active.canOrganizeShortlists &&
            active.canUseIncognito &&
            active.canViewCompatibilityInsights,
        isTrue);
    for (final end in [now, now.subtract(const Duration(minutes: 1)), null]) {
      final lapsed =
          active.copyWith(expiresAt: end, clearExpiresAt: end == null);
      expect(lapsed.isSubscribed, isFalse);
      expect(lapsed.canMessage('male'), isFalse);
      expect(lapsed.canMessage('female'), isTrue);
      expect(lapsed.canUseIncognito, isFalse);
    }
  });

  test('all locales supply every prepaid disclosure', () {
    expect(dayPassCopy.keys.toSet(),
        AppLocalizations.supportedLocales.map((l) => l.languageCode).toSet());
    for (final entry in dayPassCopy.entries) {
      expect(entry.value.length, DayPassCopy.values.length);
      for (final copy in DayPassCopy.values) {
        expect(copy.forLanguage(entry.key).trim(), isNotEmpty);
        if (entry.key != 'en') {
          expect(copy.forLanguage(entry.key), isNot(copy.forLanguage('en')));
        }
      }
    }
  });

  for (final locale in AppLocalizations.supportedLocales) {
    for (final mode in SilarahThemeMode.values) {
      testWidgets(
          '24h ${locale.languageCode} ${mode.name} selection, calls, expiry, large text',
          (tester) async {
        SharedPreferences.setMockInitialValues({});
        AppColors.activate(mode);
        final rules = CallingRules.fromJson({
          'calls_enabled': true,
          'included_minutes': 30,
          'included_period_days': 30,
          'max_call_minutes': 60
        })!;
        CallsHub.instance.rules.value = rules;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        for (final compact in [true, false]) {
          tester.view.physicalSize =
              compact ? const Size(320, 640) : const Size(430, 850);
          String plan = 'monthly';
          await tester.pumpWidget(MaterialApp(
              key: ValueKey(compact),
              theme: AppTheme.forMode(mode),
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(compact ? 1.6 : 1)),
                  child: child!),
              home: Scaffold(
                  body: StatefulBuilder(
                      builder: (context, setState) => SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Column(children: [
                            PremiumPlanCards(
                                pricing: _prices,
                                selectedPlan: plan,
                                isSmallScreen: compact,
                                onSelect: (value) =>
                                    setState(() => plan = value)),
                            PremiumIncludedFeatures(
                                dayPass: plan == 'dayPass', isFemale: compact),
                            if (plan == 'dayPass')
                              DayPassSummary(
                                  until: DateTime(2030, 5, 2, 21, 45)),
                          ]))))));
          await tester.pumpAndSettle();
          final context = tester.element(find.byType(PremiumPlanCards));
          final regular = localizeDigits(
              context.uiCopyWith(CallingRules.allowanceCopy, rules.copyValues),
              locale.languageCode);
          expect(find.textContaining(regular), findsOneWidget);
          expect(find.text(DayPassCopy.title(context)), findsOneWidget);
          for (final id in ['dayPass', 'threeMonth', 'monthly']) {
            final card = find.byKey(ValueKey('premium-plan-$id'));
            await tester.ensureVisible(card);
            await tester.pumpAndSettle();
            await tester.tap(card);
            await tester.pumpAndSettle();
            expect(plan, id);
            expect(find.textContaining(regular),
                id == 'dayPass' ? findsNothing : findsOneWidget);
            if (id == 'dayPass') {
              expect(find.textContaining(DayPassCopy.balance(context)),
                  findsNWidgets(2));
              expect(find.textContaining(DayPassCopy.calls(context)),
                  findsNWidgets(2));
              expect(find.byType(DayPassSummary), findsOneWidget);
              expect(find.text(localizeDigits('₹15', locale.languageCode)),
                  findsOneWidget);
            }
            expect(tester.takeException(), isNull);
          }
        }
      });
    }
  }
}
