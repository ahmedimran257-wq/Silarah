import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RevenueCat environment isolation', () {
    test('uses a Test Store-compatible SDK and current purchase contract', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final serviceSource = File(
        'lib/core/services/subscription_service.dart',
      ).readAsStringSync();

      expect(pubspec, contains('purchases_flutter: ^10.8.0'));
      expect(serviceSource, contains('Purchases.purchase('));
      expect(serviceSource, contains('PurchaseParams.package(package)'));
      expect(serviceSource, contains('result.customerInfo'));
      expect(serviceSource, contains('PurchasesErrorHelper.getErrorCode'));
      expect(serviceSource, contains('SubscriptionPurchaseOutcome.cancelled'));
      expect(serviceSource, contains('SubscriptionPurchaseOutcome.pending'));
      expect(
        serviceSource,
        contains('SubscriptionPurchaseOutcome.entitlementPending'),
      );
      expect(serviceSource, isNot(contains('Purchases.purchasePackage(')));
    });

    test('debug Test Store key cannot leak into release selection', () {
      final mainSource = File('lib/main.dart').readAsStringSync();
      final configSource =
          File('lib/core/config/app_config.dart').readAsStringSync();
      final installerSource =
          File('tool/install_android.ps1').readAsStringSync();

      expect(configSource,
          contains("String.fromEnvironment('REVENUECAT_TEST_KEY')"));
      expect(
        mainSource,
        contains('kDebugMode && AppConfig.revenueCatTestKey.isNotEmpty'),
      );
      expect(installerSource, contains("'REVENUECAT_TEST_KEY'"));
      expect(
        installerSource,
        contains('Debug builds must use a RevenueCat Test Store key'),
      );
      expect(
        installerSource,
        contains('Android release builds must use a RevenueCat Play Store key'),
      );
      expect(
        installerSource,
        contains("Firebase configuration does not contain com.silarah.app"),
      );
      expect(installerSource, contains('install -r'));
    });
  });

  group('paywall failure state', () {
    test('never renders placeholder prices or a zero-percent saving', () {
      final serviceSource = File(
        'lib/core/services/subscription_service.dart',
      ).readAsStringSync();
      final screenSource = File(
        'lib/features/home/screens/subscription_screen.dart',
      ).readAsStringSync();

      expect(serviceSource, isNot(contains("monthlyPrice: '--'")));
      expect(serviceSource, isNot(contains("threeMonthPrice: '--'")));
      expect(
        screenSource,
        contains('if (_pricing.source == PricingSource.loading)'),
      );
      expect(screenSource,
          contains('else if (!_pricing.isAvailable && !preview)'));
      expect(screenSource, contains('kDebugMode &&'));
      expect(screenSource, contains("AppConfig.revenueCatAndroidKey.isEmpty"));
      expect(screenSource, contains("AppConfig.revenueCatTestKey.isEmpty"));
      expect(screenSource, contains('DayPassCopy.preview(context)'));
      expect(screenSource, contains("savings! > 0"));
      expect(
        screenSource,
        isNot(contains('Premium features currently unavailable')),
      );
    });
  });

  group('store-managed cancellation', () {
    test('exposes Google Play cancellation and refund information', () {
      final paywall = File(
        'lib/features/home/screens/subscription_screen.dart',
      ).readAsStringSync();
      final billingPortal = File(
        'lib/core/services/billing_portal_service.dart',
      ).readAsStringSync();

      expect(paywall, contains('Manage Subscription'));
      expect(paywall, contains('Refund Policy'));
      expect(paywall, contains('does not automatically refund it'));
      expect(paywall, isNot(contains('24h before renewal')));
      expect(
        billingPortal,
        contains('PublicSiteLinks.googlePlaySubscriptions'),
      );
    });
  });

  group('RevenueCat entitlement contract', () {
    test('uses only the Silarah premium entitlement identifier', () {
      final serviceSource = File(
        'lib/core/services/subscription_service.dart',
      ).readAsStringSync();
      final cubitSource = File(
        'lib/core/cubits/subscription/subscription_cubit.dart',
      ).readAsStringSync();

      expect(serviceSource, contains("premium = 'premium'"));
      expect(serviceSource, isNot(contains('Noor Pro')));
      expect(serviceSource, contains('isPremiumActive'));
      expect(cubitSource, contains('SubscriptionEntitlements.isPremiumActive'));
      expect(cubitSource, isNot(contains("active['premium']")));
    });

    test('looks up regional pricing by the canonical ISO country column', () {
      final serviceSource = File(
        'lib/core/services/subscription_service.dart',
      ).readAsStringSync();

      expect(serviceSource, contains(".eq('iso_code', countryCode)"));
      expect(serviceSource, isNot(contains(".eq('code', countryCode)")));
    });

    test('webhook fails closed when its vendor secret is absent', () {
      final webhook = File(
        'supabase/functions/revenuecat-webhook/index.ts',
      ).readAsStringSync();
      expect(webhook, contains('REVENUECAT_WEBHOOK_SECRET.length < 32'));
      expect(webhook, contains('return new Response("Service Unavailable"'));
    });
  });
}
