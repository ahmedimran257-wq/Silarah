import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/subscription/subscription_state.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/features/home/screens/subscription_screen.dart';
import 'package:silarah/l10n/day_pass_copy.dart';
import 'package:silarah/l10n/digits.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/subscription/subscription_cubit.dart';
import 'package:silarah/core/services/store_checkout.dart';
import 'package:silarah/core/services/subscription_service.dart';
import 'package:silarah/core/services/supabase_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// Every way a purchase can end must leave no spinner, say something true,
// and never let a second subscription start on top of an unsettled one.

const monthly = SubscriptionCubit.monthlyProductId;
const threeMonth = SubscriptionCubit.threeMonthProductId;

Map<String, dynamic> info({bool premium = false, bool day = false}) {
  final entitlement = {
    'identifier': 'premium',
    'isActive': true,
    'willRenew': true,
    'latestPurchaseDate': '2026-01-01T00:00:00Z',
    'originalPurchaseDate': '2026-01-01T00:00:00Z',
    'productIdentifier': day ? DayPass.sku : 'silarah_monthly',
    'isSandbox': true,
    'expirationDate': '2036-01-01T00:00:00Z',
  };
  final entitlements = {if (premium) 'premium': entitlement};
  return {
    'originalAppUserId': 'fixture-user',
    'entitlements': {'all': entitlements, 'active': entitlements},
    'activeSubscriptions': [],
    'allExpirationDates': {},
    'allPurchasedProductIdentifiers': [],
    'firstSeen': '2026-01-01T00:00:00Z',
    'requestDate': '2026-09-26T00:00:00Z',
    'allPurchaseDates': {},
    'nonSubscriptionTransactions': [],
  };
}

Map<String, dynamic> package(String id, String type) => {
      'identifier': id,
      'packageType': type,
      'presentedOfferingContext': {'offeringIdentifier': 'fixture'},
      'product': {
        'identifier': id,
        'description': 'Synthetic plan',
        'title': 'Synthetic plan',
        'price': 1.0,
        'priceString': '1.00',
        'currencyCode': 'INR',
      },
    };

Map<String, dynamic> dayPackage() {
  final result = package(DayPass.sku, 'CUSTOM');
  final product = result['product'] as Map;
  product['subscriptionOptions'] = [
    {
      'id': DayPass.basePlan,
      'productId': DayPass.product,
      'storeProductId': DayPass.sku,
      'tags': [],
      'isPrepaid': true,
      'isBasePlan': true,
      'pricingPhases': [
        {
          'billingPeriod': {'unit': 'DAY', 'value': 1, 'iso8601': 'P1D'},
          'recurrenceMode': 3,
          'billingCycleCount': 1,
          'price': {
            'formatted': '₹15.00',
            'currencyCode': 'INR',
            'amountMicros': 15000000
          },
        }
      ],
    }
  ];
  return result;
}

Map<String, dynamic> offerings({bool day = false}) {
  final current = {
    'identifier': 'fixture',
    'serverDescription': 'Synthetic offering',
    'metadata': <String, Object>{},
    'availablePackages': [
      if (day) dayPackage(),
      package('silarah_monthly', 'MONTHLY'),
      package('silarah_three_month', 'THREE_MONTH'),
    ],
    'monthly': package('silarah_monthly', 'MONTHLY'),
    'threeMonth': package('silarah_three_month', 'THREE_MONTH'),
  };
  return {
    'all': {'fixture': current},
    'current': current,
  };
}

Map<String, dynamic> purchaseResult(
        {required bool premium, bool day = false}) =>
    {
      'customerInfo': info(premium: premium, day: day),
      'transaction': {
        'transactionIdentifier': 'synthetic-transaction',
        'productIdentifier': day ? DayPass.sku : 'silarah_monthly',
        'purchaseDate': '2026-09-27T00:00:00Z',
      },
    };

PlatformException storeError(PurchasesErrorCode code) =>
    PlatformException(code: '${code.index}', message: 'synthetic ${code.name}');

// Keep UI tests on the widget clock. The store-channel tests below exercise
// the real cubit against RevenueCat's method channel and the mock server.
class _CheckoutScreenCubit extends SubscriptionCubit {
  final requested = <String>[];
  @override
  Future<bool> purchase(String productId) async {
    requested.add(productId);
    if (productId != DayPass.sku) return false;
    final expiry = DateTime.now().add(const Duration(hours: 24));
    emit(SubscriptionState(
        status: SubscriptionStatus.active,
        source: PremiumEntitlementSource.dayPass,
        expiresAt: expiry,
        paidExpiresAt: expiry,
        paidPlan: SubscriptionPlan.dayPass,
        willRenew: false));
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('purchases_flutter');
  late SupabaseClient client;
  late SubscriptionCubit cubit;
  PlatformException? restoreError;
  late List<String> charged;
  late bool storePremium;
  late bool loginFails;
  late bool day;
  late String billingIdentity;
  late String serverGrant;
  late bool serverDown;
  late String checkoutStatus;
  late List<Map<String, dynamic>> checkoutRpc;
  bool settlementUnavailable = false;
  Future<Object?> Function()? onPurchase;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    charged = [];
    storePremium = false;
    day = false;
    loginFails = false;
    serverDown = false;
    checkoutStatus = 'reserved';
    checkoutRpc = [];
    settlementUnavailable = false;
    serverGrant = '[{"is_active":false,"source":"none","expires_at":null}]';
    onPurchase = null;
    restoreError = null;
    client = SupabaseClient('https://billing.example.invalid', 'fixture-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
      if (request.url.path.endsWith('begin_store_checkout')) {
        checkoutRpc.add(jsonDecode(request.body) as Map<String, dynamic>);
        final body = checkoutStatus == 'malformed'
            ? '{"status":"reserved"}'
            : jsonEncode({'status': checkoutStatus, 'lease': 'test-lease'});
        return http.Response(body, checkoutStatus == 'offline' ? 503 : 200,
            request: request, headers: {'content-type': 'application/json'});
      }
      if (request.url.path.endsWith('finish_store_checkout')) {
        checkoutRpc.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response('true', settlementUnavailable ? 503 : 200,
            request: request, headers: {'content-type': 'application/json'});
      }
      if (request.url.path.endsWith('get_my_premium_entitlement')) {
        if (serverDown) {
          return http.Response('{"message":"down"}', 503, request: request);
        }
        return http.Response(serverGrant, 200,
            request: request, headers: {'content-type': 'application/json'});
      }
      return http.Response('[]', 200,
          request: request, headers: {'content-type': 'application/json'});
    }));
    SupabaseService.initializeForTesting(client);
    cubit = SubscriptionCubit();
    billingIdentity = 'fixture-user';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getAppUserID':
          return billingIdentity;
        case 'logIn':
          if (loginFails) {
            throw storeError(PurchasesErrorCode.networkError);
          }
          return {
            'customerInfo': info(premium: storePremium, day: day),
            'created': false
          };
        case 'restorePurchases':
          if (restoreError != null) throw restoreError!;
          return info(premium: storePremium, day: day);
        case 'getCustomerInfo':
          return info(premium: storePremium, day: day);
        case 'syncAttributesAndOfferingsIfNeeded':
          return offerings(day: day);
        case 'purchaseSubscriptionOption':
          final args = call.arguments as Map;
          charged
              .add('${args['productIdentifier']}:${args['optionIdentifier']}');
          if (onPurchase != null) return onPurchase!();
          throw StateError('unexpected prepaid checkout');
        case 'purchasePackage':
          charged.add((call.arguments as Map)['packageIdentifier'] as String);
          if (onPurchase != null) return onPurchase!();
          return purchaseResult(premium: true);
      }
      return null;
    });
  });

  tearDown(() async {
    cubit.clear();
    await cubit.close();
    SupabaseService.reset();
    await client.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  const dayGrant =
      '[{"is_active":true,"source":"day_pass","expires_at":"2031-01-02T03:04:00Z"}]';
  test('license build uses only the isolated Play offering and full mapping',
      () {
    Offering catalog({bool pass = true, bool swap = false}) {
      final month = package(
          swap ? 'silarah_calls_20' : 'silarah_monthly:monthly', 'MONTHLY');
      final quarter = package('silarah_three_month:three-month', 'THREE_MONTH');
      final prepaid = dayPackage()..['identifier'] = 'day_pass';
      return Offering.fromJson({
        'identifier': DayPass.qaOfferingId,
        'serverDescription': 'QA',
        'metadata': const <String, Object>{},
        'availablePackages': [quarter, month, if (pass) prepaid],
        'monthly': month,
        'threeMonth': quarter,
      });
    }

    final live = Offerings.fromJson(offerings()).current!;
    final qa = catalog();
    Offerings both(Offering test, {bool currentQA = false}) =>
        Offerings({live.identifier: live, DayPass.qaOfferingId: test},
            current: currentQA ? test : live);
    expect(DayPass.licenseOffering(both(qa), 'IN'), same(qa));
    expect(DayPass.licenseOffering(both(qa), 'CA'), isNull);
    expect(DayPass.licenseOffering(both(qa, currentQA: true), 'IN'), isNull);
    expect(DayPass.licenseOffering(both(catalog(pass: false)), 'IN'), isNull);
    expect(DayPass.licenseOffering(both(catalog(swap: true)), 'IN'), isNull);
    expect(
        DayPass.licenseOffering(Offerings.fromJson(offerings()), 'IN'), isNull);
  });

  test(
      'prepaid checkout selects the exact option and obeys the server deadline',
      () async {
    day = true;
    await SharedPreferences.getInstance()
        .then((p) => p.setString('user_country_code', 'IN'));
    await cubit.loginUser('fixture-user');
    expect(SubscriptionService.instance.currentPricing?.dayPassPrice, '₹15');
    onPurchase = () async {
      storePremium = true;
      serverGrant = dayGrant;
      return purchaseResult(premium: true, day: true);
    };
    expect(await cubit.purchase(DayPass.sku), isTrue);
    expect(charged, [DayPass.sku]);
    expect(cubit.state.paidPlan, SubscriptionPlan.dayPass);
    expect(cubit.state.willRenew, isFalse);
    expect(cubit.state.paidExpiresAt, DateTime.utc(2031, 1, 2, 3, 4));
    expect(await cubit.purchase(monthly), isFalse);
    expect(await cubit.changePlan(SubscriptionPlan.threeMonth), isFalse);
    expect(charged, [DayPass.sku]);
    // A refunded store entry can remain cached on the device.
    serverGrant = '[{"is_active":false,"source":"none","expires_at":null}]';
    await cubit.refreshEntitlement();
    expect(cubit.state.isSubscribed, isFalse);
    expect(cubit.state.canMessage('male'), isFalse);
  });

  Future<void> startDayCheckout() async {
    day = true;
    await (await SharedPreferences.getInstance())
        .setString('user_country_code', 'IN');
    await cubit.loginUser('fixture-user');
  }

  test('rejects a stale SDK login before the prepaid sheet opens', () async {
    await startDayCheckout();
    billingIdentity = 'other-member';
    expect(await cubit.purchase(DayPass.sku), isFalse);
    expect(charged, isEmpty);
    expect(cubit.state.isSubscribed, isFalse);
  });

  test('a pass cached on the other phone cannot be restored or used', () async {
    await startDayCheckout();
    storePremium = true;
    await cubit.restore();
    expect(SubscriptionService.instance.isSubscribed, isFalse);
    expect(cubit.state.isSubscribed, isFalse);
    expect(await cubit.purchase(monthly), isFalse);
    expect(charged, isEmpty);
  });

  for (final code in [
    PurchasesErrorCode.receiptAlreadyInUseError,
    PurchasesErrorCode.receiptInUseByOtherSubscriberError
  ]) {
    test('buyer recovers despite shared Google account ${code.name}', () async {
      await startDayCheckout();
      onPurchase = () async {
        serverGrant = dayGrant;
        throw storeError(code);
      };
      expect(await cubit.purchase(DayPass.sku), isTrue);
      expect(checkoutRpc.last['p_outcome'], 'unknown');
      expect(cubit.state.isDayPass, isTrue);
      restoreError = storeError(code);
      await cubit.restore();
      expect(cubit.state.isDayPass, isTrue);
      expect(charged, [DayPass.sku]);
    });
  }

  test('leaving the account during reservation cancels before Play opens',
      () async {
    await expectLater(
      StoreCheckout.run(
        account: 'fixture-user',
        product: 'silarah_calls_20',
        action: 'pack',
        stillCurrent: () => checkoutRpc.isEmpty,
        onError: storeCheckoutError,
        open: () async => fail('Old account opened a payment sheet'),
      ),
      throwsA(isA<CheckoutBlocked>()),
    );
    expect(checkoutRpc, hasLength(2));
    expect(checkoutRpc.last['p_lease'], 'test-lease');
    expect(checkoutRpc.last['p_outcome'], 'cancelled');
  });

  for (final (action, product, outcome) in [
    ('pack', 'silarah_calls_20', 'confirmed'),
    ('switch', 'silarah_monthly', 'scheduled'),
    ('switch', 'silarah_three_month', 'confirmed'),
  ]) {
    test('a successful $product $action reports $outcome to its own lease',
        () async {
      final result = await StoreCheckout.run(
        account: 'fixture-user',
        product: product,
        action: action,
        deferred: outcome == 'scheduled',
        stillCurrent: () => true,
        onError: storeCheckoutError,
        open: () async {
          expect(checkoutRpc.single, {
            'p_account': 'fixture-user',
            'p_product': product,
            'p_action': action,
          });
          return 'completed';
        },
      );
      expect(result, 'completed');
      expect(checkoutRpc, hasLength(2));
      expect(checkoutRpc.last, {
        'p_account': 'fixture-user',
        'p_lease': 'test-lease',
        'p_outcome': outcome,
      });
    });
  }

  for (final status in [
    'opening',
    'pending',
    'confirmed',
    'unknown',
    'active',
    'malformed',
    'unavailable',
    'offline'
  ]) {
    test('day pass fails closed before Play opens on checkout $status',
        () async {
      await startDayCheckout();
      checkoutStatus = status;
      expect(await cubit.purchase(DayPass.sku), isFalse);
      expect(charged, isEmpty);
      expect(cubit.state.isLoading, isFalse);
      expect(cubit.state.isSubscribed, isFalse);
      expect(checkoutRpc.single, {
        'p_account': 'fixture-user',
        'p_product': DayPass.product,
        'p_action': 'buy',
      });
      if (status == 'opening') {
        expect(cubit.state.error, contains('already in progress'));
      }
    });
  }

  for (final entry in {
    PurchasesErrorCode.purchaseCancelledError: 'cancelled',
    PurchasesErrorCode.paymentPendingError: 'pending',
    PurchasesErrorCode.storeProblemError: 'unknown',
    PurchasesErrorCode.networkError: 'unknown',
  }.entries) {
    test('returns only its own lease on ${entry.key.name}', () async {
      await startDayCheckout();
      onPurchase = () async => throw storeError(entry.key);
      await cubit.purchase(DayPass.sku);
      expect(charged, [DayPass.sku]);
      expect(checkoutRpc, hasLength(2));
      expect(checkoutRpc.last, {
        'p_account': 'fixture-user',
        'p_lease': 'test-lease',
        'p_outcome': entry.value,
      });
    });
  }

  test('settlement outage cannot turn a completed purchase into a failure',
      () async {
    await cubit.loginUser('fixture-user');
    settlementUnavailable = true;
    expect(await cubit.purchase(monthly), isTrue);
    expect(checkoutRpc.last['p_outcome'], 'confirmed');
    expect(charged, ['silarah_monthly']);
    expect(cubit.state.isSubscribed, isTrue);
  });

  test('day pass waits for server confirmation and restores after a restart',
      () async {
    await startDayCheckout();
    onPurchase = () async {
      storePremium = true;
      return purchaseResult(premium: true, day: true);
    };
    expect(await cubit.purchase(DayPass.sku), isFalse);
    expect(cubit.state.isSubscribed, isFalse);
    expect(cubit.state.successMessage, contains('syncing'));
    expect(await cubit.purchase(monthly), isFalse);
    expect(charged, [DayPass.sku]);
    cubit.clear();
    await cubit.close();
    cubit = SubscriptionCubit();
    await cubit.loginUser('fixture-user');
    expect(cubit.state.canMessage('male'), isFalse);
    serverGrant = dayGrant;
    await cubit.restore();
    expect(cubit.state.isDayPass && cubit.state.hasPaidPremium, isTrue);
    expect(cubit.state.willRenew, isFalse);
    expect(cubit.state.expiresAt, DateTime.utc(2031, 1, 2, 3, 4));
    expect(charged, [DayPass.sku]);
  });

  test('interrupted Play result after approval recovers without another sale',
      () async {
    await startDayCheckout();
    onPurchase = () => throw storeError(PurchasesErrorCode.storeProblemError);
    expect(await cubit.purchase(DayPass.sku), isFalse);
    expect(cubit.state.error, contains('If you were charged'));
    expect(cubit.state.hasPaidPremium, isFalse);
    expect(await UnconfirmedPurchaseMemory.plan('fixture-user'),
        SubscriptionPlan.dayPass);
    expect(await cubit.purchase(monthly), isFalse);
    storePremium = true;
    serverGrant = dayGrant;
    await cubit.restore();
    expect(cubit.state.isDayPass && cubit.state.hasPaidPremium, isTrue);
    expect(await UnconfirmedPurchaseMemory.plan('fixture-user'), isNull);
    expect(charged, [DayPass.sku]);
  });

  test('a pending pass survives restart and never starts a recurring payment',
      () async {
    await startDayCheckout();
    onPurchase = () => throw storeError(PurchasesErrorCode.paymentPendingError);
    expect(await cubit.purchase(DayPass.sku), isFalse);
    expect(await UnconfirmedPurchaseMemory.plan('fixture-user'),
        SubscriptionPlan.dayPass);
    cubit.clear();
    await cubit.loginUser('fixture-user');
    await cubit.restore();
    expect(cubit.state.hasPaidPremium, isFalse);
    expect(await cubit.purchase(threeMonth), isFalse);
    storePremium = true;
    serverGrant = dayGrant;
    await cubit.restore();
    expect(cubit.state.hasPaidPremium, isTrue);
    expect(await UnconfirmedPurchaseMemory.plan('fixture-user'), isNull);
    expect(charged, [DayPass.sku]);
  });

  test('cancelling the day pass leaves the account free and retryable',
      () async {
    await startDayCheckout();
    onPurchase =
        () => throw storeError(PurchasesErrorCode.purchaseCancelledError);
    expect(await cubit.purchase(DayPass.sku), isFalse);
    expect(cubit.state.isLoading || cubit.state.isSubscribed, isFalse);
    expect(await UnconfirmedPurchaseMemory.plan('fixture-user'), isNull);
    expect(charged, [DayPass.sku]);
  });

  for (final (index, locale) in AppLocalizations.supportedLocales.indexed) {
    testWidgets('prepaid checkout screen to expiry in ${locale.languageCode}',
        (tester) async {
      day = true;
      tester.view.physicalSize = const Size(340, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final mode =
          SilarahThemeMode.values[index % SilarahThemeMode.values.length];
      AppColors.activate(mode);
      addTearDown(() => AppColors.activate(SilarahThemeMode.ivoryEmerald));
      await tester.runAsync(() async {
        await (await SharedPreferences.getInstance())
            .setString('user_country_code', 'IN');
        await cubit.loginUser('fixture-user');
      });
      final checkout = _CheckoutScreenCubit();
      addTearDown(checkout.close);
      await tester.pumpWidget(MaterialApp(
        locale: locale,
        theme: AppTheme.forMode(mode),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MultiBlocProvider(providers: [
          BlocProvider(create: (_) => AuthCubit()),
          BlocProvider<SubscriptionCubit>.value(value: checkout),
        ], child: const SubscriptionScreen()),
      ));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('premium-plan-dayPass'));
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<PremiumPlanCards>(find.byType(PremiumPlanCards))
              .selectedPlan,
          'dayPass');
      expect(checkout.requested, isEmpty);
      final lang = locale.languageCode;
      final button = find.text(
          localizeDigits('${DayPassCopy.buy.forLanguage(lang)} · ₹15', lang));
      expect(button.hitTestable(), findsOneWidget);
      expect(find.text(DayPassCopy.once.forLanguage(lang)), findsOneWidget);
      if (lang == 'en') {
        final monthlyCard = find.byKey(const ValueKey('premium-plan-monthly'));
        await tester.ensureVisible(monthlyCard);
        await tester.pumpAndSettle();
        await tester.tap(monthlyCard);
        await tester.pumpAndSettle();
        expect(button, findsNothing);
        await tester.runAsync(SubscriptionService.instance.retryPricing);
        await tester.pumpAndSettle();
        expect(
            tester
                .widget<PremiumPlanCards>(find.byType(PremiumPlanCards))
                .selectedPlan,
            'monthly');
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        await tester.tap(card);
        await tester.pumpAndSettle();
        day = false;
        await tester.runAsync(SubscriptionService.instance.retryPricing);
        await tester.pumpAndSettle();
        expect(card, findsNothing);
        expect(find.text(DayPassCopy.choose.forLanguage(lang)), findsOneWidget);
        expect(checkout.requested, isEmpty);
        day = true;
        await tester.runAsync(SubscriptionService.instance.retryPricing);
        await tester.pumpAndSettle();
        expect(button.hitTestable(), findsOneWidget);
      }
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(checkout.requested, [DayPass.sku]);
      expect(find.byType(DayPassSummary), findsOneWidget);
      expect(find.byKey(const ValueKey('plan-switch-button')), findsNothing);
      expect(find.textContaining(DayPassCopy.ends.forLanguage(lang)),
          findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      cubit.clear();
    });
  }

  test(
      'server-only day pass is paid, cannot switch and carries no renewal flag',
      () async {
    serverGrant = dayGrant;
    await cubit.loginUser('fixture-user');
    expect(cubit.state.isDayPass, isTrue);
    expect(cubit.state.hasPaidPremium, isTrue);
    expect(cubit.state.willRenew, isFalse);
    expect(await cubit.purchase(DayPass.sku), isFalse);
    expect(charged, isEmpty);
  });

  test('no option or unknown ID never buys monthly as a fallback', () async {
    await cubit.loginUser('fixture-user');
    expect(await cubit.purchase(DayPass.sku), isFalse);
    expect(await cubit.purchase('unknown-product'), isFalse);
    expect(charged, isEmpty);
  });

  group('every store error after the payment sheet opens', () {
    for (final code in PurchasesErrorCode.values) {
      test('${code.name}: no spinner, a true message', () async {
        await cubit.loginUser('fixture-user');
        onPurchase = () => throw storeError(code);
        expect(await cubit.purchase(monthly), isFalse);
        final state = cubit.state;
        expect(state.isLoading, isFalse);
        expect(state.isSubscribed, isFalse);
        switch (code) {
          case PurchasesErrorCode.purchaseCancelledError:
            expect(state.error, isNull);
            expect(state.successMessage, isNull);
          case PurchasesErrorCode.paymentPendingError:
            expect(state.successMessage, contains('pending'));
          default:
            expect(state.error, isNotNull);
        }
        if (unconfirmedPurchaseErrorCodes.contains(code)) {
          // Play may have charged; never say it failed or invite a retry.
          expect(state.error, contains('If you were charged'));
        }
      });
    }
  });

  test('an unrecognised store error after the sheet opens is not a failure',
      () async {
    await cubit.loginUser('fixture-user');
    onPurchase =
        () => throw PlatformException(code: 'UNEXPECTED', message: 'synthetic');
    expect(await cubit.purchase(monthly), isFalse);
    expect(cubit.state.isLoading, isFalse);
    expect(cubit.state.error, contains('If you were charged'));
    // And the other plan waits until it settles.
    charged.clear();
    expect(await cubit.purchase(threeMonth), isFalse);
    expect(charged, isEmpty);
  });

  test('already owned and active: Premium on, no second charge', () async {
    await cubit.loginUser('fixture-user');
    onPurchase = () {
      storePremium = true;
      throw storeError(PurchasesErrorCode.productAlreadyPurchasedError);
    };
    expect(await cubit.purchase(monthly), isTrue);
    expect(cubit.state.hasPaidPremium, isTrue);
    expect(cubit.state.successMessage, contains('existing'));
  });

  test('already owned but not yet visible: points to Restore', () async {
    await cubit.loginUser('fixture-user');
    onPurchase =
        () => throw storeError(PurchasesErrorCode.productAlreadyPurchasedError);
    expect(await cubit.purchase(monthly), isFalse);
    expect(cubit.state.error, contains('Restore Purchase'));
    expect(cubit.state.isLoading, isFalse);
  });

  test('charged but Premium not granted yet: told so, other plan waits',
      () async {
    await cubit.loginUser('fixture-user');
    onPurchase = () async => purchaseResult(premium: false);
    expect(await cubit.purchase(monthly), isFalse);
    expect(cubit.state.successMessage, contains('accepted the purchase'));
    charged.clear();
    expect(await cubit.purchase(threeMonth), isFalse);
    expect(charged, isEmpty);
  });

  test('a pending payment that completes unlocks Premium without a charge',
      () async {
    await cubit.loginUser('fixture-user');
    onPurchase = () => throw storeError(PurchasesErrorCode.paymentPendingError);
    await cubit.purchase(monthly);
    storePremium = true; // Google Play confirmed it later.
    charged.clear();
    expect(await cubit.purchase(threeMonth), isTrue);
    expect(charged, isEmpty);
    expect(await UnconfirmedPurchaseMemory.plan('fixture-user'), isNull);
  });

  test("one account's pending payment does not block another account",
      () async {
    await cubit.loginUser('first-user');
    onPurchase = () => throw storeError(PurchasesErrorCode.paymentPendingError);
    await cubit.purchase(monthly);
    await cubit.logoutUser();
    await cubit.loginUser('second-user');
    onPurchase = null;
    charged.clear();
    expect(await cubit.purchase(threeMonth), isTrue);
    expect(charged, ['silarah_three_month']);
  });

  test('a successful purchase still unlocks Premium when the server is down',
      () async {
    await cubit.loginUser('fixture-user');
    serverDown = true;
    expect(await cubit.purchase(monthly), isTrue);
    expect(cubit.state.hasPaidPremium, isTrue);
    expect(cubit.state.isLoading, isFalse);
    expect(cubit.state.successMessage, contains('Premium is now active'));
  });

  test('Premium the server already knows blocks buying again', () async {
    serverGrant = '[{"is_active":true,"source":"paid",'
        '"expires_at":"2036-01-01T00:00:00Z"}]';
    await cubit.loginUser('fixture-user');
    expect(await cubit.purchase(threeMonth), isFalse);
    expect(charged, isEmpty);
    expect(cubit.state.error, contains('already active'));
  });

  test('free referral Premium cannot be overpaid', () async {
    serverGrant = '[{"is_active":true,"source":"referral",'
        '"expires_at":"2036-01-01T00:00:00Z"}]';
    await cubit.loginUser('fixture-user');
    expect(await cubit.purchase(monthly), isFalse);
    expect(charged, isEmpty);
    expect(cubit.state.error, contains('referral'));
    expect(cubit.state.isLoading, isFalse);
  });

  test('no store sign-in: the payment sheet never opens', () async {
    loginFails = true;
    await cubit.loginUser('fixture-user');
    expect(await cubit.purchase(monthly), isFalse);
    expect(charged, isEmpty);
    expect(cubit.state.error, contains('Check your internet'));
    expect(cubit.state.isLoading, isFalse);
  });

  test('restore finds nothing: no Premium and nothing charged', () async {
    await cubit.loginUser('fixture-user');
    await cubit.restore();
    expect(cubit.state.isSubscribed, isFalse);
    expect(cubit.state.hasPaidPremium, isFalse);
    expect(charged, isEmpty);
    expect(cubit.state.error, contains('No previous purchases'));
  });

  test('restore of a purchase owned by another account grants nothing',
      () async {
    await cubit.loginUser('fixture-user');
    restoreError = storeError(PurchasesErrorCode.receiptAlreadyInUseError);
    await cubit.restore();
    expect(cubit.state.isSubscribed, isFalse);
    expect(cubit.state.error, contains('another Silarah account'));
  });

  test('restore that fails for any other reason asks to retry', () async {
    await cubit.loginUser('fixture-user');
    restoreError = storeError(PurchasesErrorCode.networkError);
    await cubit.restore();
    expect(cubit.state.isSubscribed, isFalse);
    expect(cubit.state.error, 'Restore failed. Please try again.');
  });

  test('restore while a purchase is open waits its turn', () async {
    await cubit.loginUser('fixture-user');
    final gate = Completer<Object?>();
    onPurchase = () => gate.future;
    final purchase = cubit.purchase(monthly);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final restore = cubit.restore();
    storePremium = true;
    gate.complete(purchaseResult(premium: true));
    expect(await purchase, isTrue);
    await restore;
    expect(charged, ['silarah_monthly']);
    expect(cubit.state.hasPaidPremium, isTrue);
    expect(cubit.state.isLoading, isFalse);
  });
}
