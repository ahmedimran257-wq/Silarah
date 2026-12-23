// SILARAH - RevenueCat Subscription Service
// Pricing comes from RevenueCat, with country/tier offering selection.
// No hardcoded prices.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';
import 'my_account_snapshot.dart';
import 'store_checkout.dart';
import 'supabase_service.dart';

class DisplayPricing {
  const DisplayPricing({
    required this.monthlyPrice,
    required this.threeMonthPrice,
    required this.savingsPercent,
    required this.source,
    this.countryCode,
    this.dayPassPrice,
    this.pricingTier,
    this.offeringId,
  });

  final String? dayPassPrice;
  final String monthlyPrice;
  final String threeMonthPrice;
  final int savingsPercent;
  final PricingSource source;
  final String? countryCode;
  final String? pricingTier;
  final String? offeringId;

  factory DisplayPricing.fromPackages({
    required Package monthlyPackage,
    required Package threeMonthPackage,
    SubscriptionOption? dayPass,
    String? countryCode,
    String? pricingTier,
    String? offeringId,
  }) {
    final monthlyProduct = monthlyPackage.storeProduct;
    final threeMonthProduct = threeMonthPackage.storeProduct;
    final threeMonthlyPayments = monthlyProduct.price * 3;
    final savings = threeMonthlyPayments > 0
        ? ((1 - (threeMonthProduct.price / threeMonthlyPayments)) * 100).round()
        : 0;

    return DisplayPricing(
      dayPassPrice: dayPass == null
          ? null
          : wholePriceLabel(dayPass.pricingPhases.single.price.formatted),
      monthlyPrice: wholePriceLabel(monthlyProduct.priceString),
      threeMonthPrice: wholePriceLabel(threeMonthProduct.priceString),
      savingsPercent: savings,
      source: PricingSource.revenueCat,
      countryCode: countryCode,
      pricingTier: pricingTier,
      offeringId: offeringId,
    );
  }

  factory DisplayPricing.unavailable() => const DisplayPricing(
        monthlyPrice: '',
        threeMonthPrice: '',
        savingsPercent: 0,
        source: PricingSource.unavailable,
      );

  factory DisplayPricing.loading() => const DisplayPricing(
        monthlyPrice: '',
        threeMonthPrice: '',
        savingsPercent: 0,
        source: PricingSource.loading,
      );

  bool get isAvailable => source == PricingSource.revenueCat;
}

enum PricingSource { loading, revenueCat, unavailable, preview }

enum SubscriptionPlan { monthly, threeMonth, dayPass }

/// A dedicated Play prepaid base plan. Never let an offer, a renewing plan,
/// or a similarly priced consumable be selected for the one-day action.
abstract final class DayPass {
  static const product = 'silarah_day_pass';
  static const basePlan = 'day-pass';
  static const sku = '$product:$basePlan';
  static const qaOfferingId = 'qa_india_day_pass';

  // An incomplete QA catalog must never silently route to the public plans.
  // Play omits a draft base plan even if RevenueCat has the package mapping.
  static Offering? licenseOffering(Offerings offerings, String? country) {
    final qa = offerings.getOffering(qaOfferingId);
    if (qa == null ||
        qa.identifier != qaOfferingId ||
        offerings.current?.identifier == qaOfferingId ||
        qa.getPackage('day_pass')?.storeProduct.identifier != sku ||
        qa.monthly?.storeProduct.identifier != 'silarah_monthly:monthly' ||
        qa.threeMonth?.storeProduct.identifier !=
            'silarah_three_month:three-month' ||
        fromOffering(qa, country) == null) {
      return null;
    }
    return qa;
  }

  static SubscriptionOption? option(
      Iterable<StoreProduct> products, String? country) {
    if (country != 'IN') return null;
    for (final item in products) {
      if (item.identifier != sku) continue;
      for (final opt
          in item.subscriptionOptions ?? const <SubscriptionOption>[]) {
        if (opt.productId != product ||
            opt.id != basePlan ||
            !opt.isPrepaid ||
            !opt.isBasePlan ||
            opt.pricingPhases.length != 1) {
          continue;
        }
        final phase = opt.pricingPhases.single;
        if (phase.billingPeriod?.iso8601 == 'P1D' &&
            phase.recurrenceMode == RecurrenceMode.nonRecurring &&
            phase.price.currencyCode == 'INR' &&
            phase.price.amountMicros == 15000000 &&
            phase.price.formatted.trim().isNotEmpty) {
          return opt;
        }
      }
    }
    return null;
  }

  static SubscriptionOption? fromOffering(Offering offering, String? country) =>
      option(offering.availablePackages.map((p) => p.storeProduct), country);
}

/// Store outcomes that need materially different product behavior.
///
/// A cancellation is intentionally silent, a pending payment must not unlock
/// Premium, and a completed store transaction without the expected entitlement
/// must never be reported as a failed charge.
enum SubscriptionPurchaseOutcome {
  purchased,
  cancelled,
  pending,
  alreadyPurchased,
  entitlementPending,

  /// The store sheet opened but the result never arrived (connection lost).
  /// Google Play may have charged; RevenueCat posts it when back online.
  unconfirmed,

  /// An earlier payment for the other plan is pending or unconfirmed, so
  /// buying this plan could start a second subscription.
  otherPlanUnconfirmed,

  /// The Premium subscription is on account hold. Fixing the payment in
  /// Google Play restores it; buying again would charge twice.
  billingIssue,

  /// A plan switch took effect now: the member is on the new plan.
  planChanged,

  /// A plan switch is booked for the next renewal; the current plan runs on
  /// until then.
  planChangeScheduled,

  /// The member is already on the plan they asked to switch to.
  samePlan,

  /// No active Google Play plan of this account to switch from (a referral
  /// or test grant, or a store answer that is not current).
  noPlanToChange,
  failed,
}

/// How switching between the two Play subscriptions runs.
///
/// Monthly and 3-month are separate Play subscriptions. Google allows
/// "charge the prorated difference" only when the price per day goes up,
/// and the 3-month plan is cheaper per day, so it cannot be used here:
/// - monthly → 3 months: CHARGE_FULL_PRICE. Play charges the 3-month price
///   now, the new plan starts today, and the unused value of the monthly
///   plan is added to it as extra days. Nothing already paid is lost.
/// - 3 months → monthly: DEFERRED. Nothing is charged today; the 3-month
///   plan runs to its end and then renews as monthly. Google recommends
///   deferring a move to a cheaper plan.
abstract final class PlanSwitch {
  static const monthlySubscriptionId = 'silarah_monthly';
  static const threeMonthSubscriptionId = 'silarah_three_month';

  /// Play reports products as "subscriptionId:basePlanId".
  static String subscriptionIdOf(String productId) =>
      productId.split(':').first;

  static SubscriptionPlan? planOf(String? productId) {
    if (productId == null) return null;
    if (productId == DayPass.sku || productId == DayPass.product) {
      return SubscriptionPlan.dayPass;
    }
    return switch (subscriptionIdOf(productId)) {
      monthlySubscriptionId => SubscriptionPlan.monthly,
      threeMonthSubscriptionId => SubscriptionPlan.threeMonth,
      _ => null,
    };
  }

  static SubscriptionPlan otherPlan(SubscriptionPlan plan) =>
      plan == SubscriptionPlan.monthly
          ? SubscriptionPlan.threeMonth
          : SubscriptionPlan.monthly;

  static StoreReplacementMode modeFor(SubscriptionPlan to) =>
      to == SubscriptionPlan.threeMonth
          ? StoreReplacementMode.chargeFullPrice
          : StoreReplacementMode.deferred;

  static bool takesEffectNow(SubscriptionPlan to) =>
      modeFor(to) != StoreReplacementMode.deferred;
}

/// Remembers, per account, a switch booked for the next renewal. Neither
/// RevenueCat nor Play reports a pending deferred change to the app, so
/// without this the screen would offer the same switch again.
class ScheduledPlanChangeMemory {
  ScheduledPlanChangeMemory._();

  static String _key(String userId) => 'subscription_plan_change_$userId';

  static Future<void> remember(
    String userId,
    SubscriptionPlan plan,
    DateTime startsAt,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _key(userId), '${plan.name}|${startsAt.millisecondsSinceEpoch}');
  }

  /// The booked plan and when it starts, while the booking still stands:
  /// the member is still on the other plan and the start is not long past.
  static Future<({SubscriptionPlan plan, DateTime startsAt})?> read(
    String userId, {
    required SubscriptionPlan? currentPlan,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final parts = prefs.getString(_key(userId))?.split('|');
    final at =
        parts == null || parts.length != 2 ? null : int.tryParse(parts[1]);
    SubscriptionPlan? plan;
    for (final value in SubscriptionPlan.values) {
      if (parts != null && value.name == parts[0]) plan = value;
    }
    if (plan == null || at == null) {
      await prefs.remove(_key(userId));
      return null;
    }
    final startsAt = DateTime.fromMillisecondsSinceEpoch(at);
    // Once the new plan is in force, or a day after it should have been,
    // the booking is history (taken effect, or undone in Google Play).
    final settled = currentPlan == null ||
        currentPlan == SubscriptionPlan.dayPass ||
        plan == SubscriptionPlan.dayPass ||
        currentPlan == plan ||
        (now ?? DateTime.now()).isAfter(startsAt.add(const Duration(days: 1)));
    if (settled) {
      await prefs.remove(_key(userId));
      return null;
    }
    return (plan: plan, startsAt: startsAt);
  }

  static Future<void> clear(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key(userId));
  }
}

class SubscriptionPurchaseResult {
  const SubscriptionPurchaseResult({
    required this.outcome,
    this.customerInfo,
    this.errorCode,
  });

  final SubscriptionPurchaseOutcome outcome;
  final CustomerInfo? customerInfo;
  final PurchasesErrorCode? errorCode;
}

SubscriptionPurchaseOutcome classifySubscriptionPurchaseError(
  PurchasesErrorCode code,
) {
  return switch (code) {
    PurchasesErrorCode.purchaseCancelledError =>
      SubscriptionPurchaseOutcome.cancelled,
    PurchasesErrorCode.paymentPendingError =>
      SubscriptionPurchaseOutcome.pending,
    PurchasesErrorCode.productAlreadyPurchasedError =>
      SubscriptionPurchaseOutcome.alreadyPurchased,
    _ => SubscriptionPurchaseOutcome.failed,
  };
}

/// RevenueCat's helper parses the code as a number and throws on anything
/// else. Thrown inside a catch, that escaped as a generic "purchase failed"
/// even after the payment sheet had opened, when Play may have charged.
PurchasesErrorCode storeErrorCode(PlatformException error) {
  try {
    return PurchasesErrorHelper.getErrorCode(error);
  } on FormatException {
    return PurchasesErrorCode.unknownError;
  }
}

/// Canonical RevenueCat entitlement mapping.
abstract final class SubscriptionEntitlements {
  static const String premium = 'premium';

  static EntitlementInfo? activePremium(CustomerInfo info) {
    return info.entitlements.active[premium];
  }

  static bool isPremiumActive(CustomerInfo info) {
    final premiumInfo = activePremium(info);
    if (PlanSwitch.planOf(premiumInfo?.productIdentifier) ==
        SubscriptionPlan.dayPass) {
      return DateTime.tryParse(premiumInfo?.expirationDate ?? '')
              ?.isAfter(DateTime.now()) ??
          false;
    }
    return premiumInfo != null;
  }

  /// Google Play account hold: the renewal payment failed, access is paused,
  /// and the subscription still recovers if the member fixes the payment.
  /// Bounded by Play's longest hold so a lapsed member can always buy again.
  static bool isOnAccountHold(CustomerInfo info, {DateTime? now}) {
    final premium = info.entitlements.all[SubscriptionEntitlements.premium];
    if (premium == null ||
        premium.isActive ||
        premium.billingIssueDetectedAt == null ||
        premium.unsubscribeDetectedAt != null) {
      return false;
    }
    final expiry = DateTime.tryParse(premium.expirationDate ?? '');
    if (expiry == null) return false;
    return (now ?? DateTime.now()).difference(expiry) <
        const Duration(days: 60);
  }
}

/// RevenueCat error codes that can follow a completed Google Play charge
/// whose receipt never reached RevenueCat.
const unconfirmedPurchaseErrorCodes = {
  // Play can report success before the billing activity is interrupted.
  // In that case the SDK can still return storeProblemError to the app.
  PurchasesErrorCode.storeProblemError,
  PurchasesErrorCode.networkError,
  PurchasesErrorCode.offlineConnectionError,
  PurchasesErrorCode.unknownError,
  PurchasesErrorCode.unknownBackendError,
  PurchasesErrorCode.unexpectedBackendResponseError,
};

/// Remembers, per account, a payment that is pending or whose result was
/// lost, so the other plan cannot be bought on top of it. Monthly and
/// 3-month are separate Play subscriptions; Play only blocks re-buying the
/// same one.
class UnconfirmedPurchaseMemory {
  UnconfirmedPurchaseMemory._();

  /// Long enough for Play's slow payment methods to settle and for its
  /// three-day refund of a purchase RevenueCat never acknowledged.
  static const window = Duration(hours: 72);

  static String _key(String userId) => 'subscription_unconfirmed_$userId';

  static Future<void> remember(
    String userId,
    SubscriptionPlan plan, {
    required bool pending,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    await prefs.setString(
        _key(userId), '${plan.name}|$at|${pending ? 'pending' : 'lost'}');
  }

  /// The plan of a fresh unconfirmed payment, if any.
  static Future<SubscriptionPlan?> plan(String userId, {DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    final parts = prefs.getString(_key(userId))?.split('|');
    if (parts == null || parts.length != 3) return null;
    final at = int.tryParse(parts[1]);
    if (at == null) return null;
    final age = (now ?? DateTime.now())
        .difference(DateTime.fromMillisecondsSinceEpoch(at));
    if (age > window) return null;
    for (final plan in SubscriptionPlan.values) {
      if (plan.name == parts[0]) return plan;
    }
    return null;
  }

  /// Whether the fresh unconfirmed payment is one Play holds as pending
  /// (a restore cannot settle it), rather than a lost result.
  static Future<bool> isPending(String userId, {DateTime? now}) async {
    if (await plan(userId, now: now) == null) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_key(userId))?.endsWith('|pending') ?? false;
  }

  /// Premium became active, or a restore found nothing (which settles a lost
  /// result but not a payment Play still holds as pending).
  static Future<void> clear(String userId, {bool keepPending = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if (keepPending &&
        (prefs.getString(_key(userId))?.endsWith('|pending') ?? false)) {
      return;
    }
    await prefs.remove(_key(userId));
  }
}

String storeCheckoutError(PlatformException error) {
  final code = storeErrorCode(error);
  if (code == PurchasesErrorCode.paymentPendingError) return 'pending';
  return unconfirmedPurchaseErrorCodes.contains(code) ? 'unknown' : 'cancelled';
}

String _checkoutProduct(SubscriptionPlan plan) => switch (plan) {
      SubscriptionPlan.dayPass => DayPass.product,
      SubscriptionPlan.monthly => PlanSwitch.monthlySubscriptionId,
      SubscriptionPlan.threeMonth => PlanSwitch.threeMonthSubscriptionId,
    };

SubscriptionPurchaseResult _blocked(CheckoutBlocked error) {
  if (error.reason == 'active') {
    return const SubscriptionPurchaseResult(
        outcome: SubscriptionPurchaseOutcome.alreadyPurchased);
  }
  if (error.reason == 'pending') {
    return const SubscriptionPurchaseResult(
        outcome: SubscriptionPurchaseOutcome.otherPlanUnconfirmed,
        errorCode: PurchasesErrorCode.paymentPendingError);
  }
  if (error.reason == 'unknown' || error.reason == 'confirmed') {
    return const SubscriptionPurchaseResult(
        outcome: SubscriptionPurchaseOutcome.otherPlanUnconfirmed);
  }
  if (error.reason == 'scheduled') {
    return const SubscriptionPurchaseResult(
        outcome: SubscriptionPurchaseOutcome.planChangeScheduled);
  }
  return SubscriptionPurchaseResult(
      outcome: SubscriptionPurchaseOutcome.failed,
      errorCode: error.reason == 'opening'
          ? PurchasesErrorCode.operationAlreadyInProgressError
          : PurchasesErrorCode.networkError);
}

class SubscriptionService {
  SubscriptionService._();
  static final instance = SubscriptionService._();

  // On Google Play, an eligible prepaid plan can be absent from the catalog
  // unless BillingClient opts in. Pending payments still grant no access.
  static PurchasesConfiguration storeConfiguration(String sdkKey) =>
      PurchasesConfiguration(sdkKey)
        ..pendingTransactionsForPrepaidPlansEnabled =
            sdkKey.startsWith('goog_');

  final _pricingController = StreamController<DisplayPricing>.broadcast();

  Stream<DisplayPricing> get pricingStream => _pricingController.stream;

  DisplayPricing? _currentPricing;
  DisplayPricing? get currentPricing => _currentPricing;

  bool _isSubscribed = false;
  bool get isSubscribed => _isSubscribed;

  CustomerInfo? _customerInfo;
  CustomerInfo? get customerInfo => _customerInfo;

  Timer? _retryTimer;
  int _retryCount = 0;
  static const _maxRetries = 3;
  static const _retryInterval = Duration(seconds: 30);

  String? _countryCode;
  String? _pricingTier;
  Offering? _activeOffering;
  int _sessionGeneration = 0;
  String? _userId;

  Future<void> initialize({required String userId}) async {
    final generation = _sessionGeneration;
    _userId = userId;
    try {
      _retryTimer?.cancel();
      _retryCount = 0;
      await _syncSubscriberAttributes(userId, generation);
      if (generation != _sessionGeneration) return;
      await _refreshPricing();
    } catch (e) {
      debugPrint('[SubscriptionService] RevenueCat init error: $e');
      if (generation != _sessionGeneration) return;
      _setPricingUnavailable();
      _scheduleRetry();
    }
  }

  Future<void> retryPricing() async {
    _retryCount = 0;
    await _refreshPricing();
  }

  // A shared Play account can deliver the same receipt to two different
  // RevenueCat identities. Only the signed-in buyer's server grant counts.
  static bool _receiptConflict(PurchasesErrorCode code) =>
      code == PurchasesErrorCode.receiptAlreadyInUseError ||
      code == PurchasesErrorCode.receiptInUseByOtherSubscriberError;

  static bool _storePass(CustomerInfo info) =>
      PlanSwitch.planOf(
          SubscriptionEntitlements.activePremium(info)?.productIdentifier) ==
      SubscriptionPlan.dayPass;

  Future<bool> _verifiedPass(int generation, {bool wait = false}) async {
    final account = _userId;
    final signedIn = SupabaseService.currentUserId;
    bool current() =>
        account != null &&
        account == _userId &&
        generation == _sessionGeneration &&
        (signedIn == null || signedIn == account) &&
        SupabaseService.currentUserId == signedIn;
    for (final seconds in wait ? const [0, 1, 2, 4] : const [0]) {
      if (seconds > 0) await Future<void>.delayed(Duration(seconds: seconds));
      if (!current()) return false;
      try {
        final reply = await SupabaseService.client
            .rpc('get_my_premium_entitlement')
            .timeout(const Duration(seconds: 4));
        final row = reply is List && reply.length == 1 ? reply.single : reply;
        if (!current()) return false;
        if (row is Map &&
            row['is_active'] == true &&
            row['source'] == 'day_pass' &&
            (DateTime.tryParse(row['expires_at']?.toString() ?? '')
                    ?.isAfter(DateTime.now()) ??
                false)) {
          return true;
        }
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  Future<SubscriptionPurchaseResult> purchase({
    required SubscriptionPlan plan,
  }) async {
    final generation = _sessionGeneration;
    final userId = _userId;
    var storeOpened = false;
    try {
      Offering? offering = _activeOffering;
      if (offering == null) {
        final offerings = await Purchases.syncAttributesAndOfferingsIfNeeded();
        if (generation != _sessionGeneration) {
          return const SubscriptionPurchaseResult(
              outcome: SubscriptionPurchaseOutcome.failed);
        }
        offering = _selectOffering(offerings);
      }
      if (offering == null) throw Exception('No offerings available');

      final day = plan == SubscriptionPlan.dayPass
          ? DayPass.fromOffering(offering, _countryCode)
          : null;
      final package = switch (plan) {
        SubscriptionPlan.dayPass => null,
        SubscriptionPlan.monthly => offering.monthly,
        SubscriptionPlan.threeMonth => offering.threeMonth,
      };
      final PurchaseParams params;
      if (day != null) {
        params = PurchaseParams.subscriptionOption(day);
      } else if (package != null) {
        params = PurchaseParams.package(package);
      } else {
        throw Exception('Package not available');
      }

      // Monthly and 3-month are separate Play subscriptions: buying one while
      // the other is active starts a second subscription and charges twice.
      // The paywall hides plans from subscribers, but its state can be stale
      // (offline start, purchase on another device), so ask the store live.
      // The SDK cache can be minutes old; a purchase made elsewhere since
      // then must count.
      await Purchases.invalidateCustomerInfoCache();
      final current = await Purchases.getCustomerInfo();
      if (generation != _sessionGeneration) {
        return const SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.failed);
      }
      if (SubscriptionEntitlements.isPremiumActive(current)) {
        final active = !_storePass(current) || await _verifiedPass(generation);
        if (generation != _sessionGeneration || !active) {
          return const SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.failed,
            errorCode: PurchasesErrorCode.receiptAlreadyInUseError,
          );
        }
        _customerInfo = current;
        _isSubscribed = true;
        if (userId != null) await UnconfirmedPurchaseMemory.clear(userId);
        return SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.alreadyPurchased,
          customerInfo: current,
        );
      }
      if (SubscriptionEntitlements.isOnAccountHold(current)) {
        _customerInfo = current;
        return SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.billingIssue,
          customerInfo: current,
        );
      }
      // A pending or lost payment is invisible to RevenueCat until Play
      // settles it.
      final unconfirmedPlan =
          userId == null ? null : await UnconfirmedPurchaseMemory.plan(userId);
      if (generation != _sessionGeneration) {
        return const SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.failed);
      }
      if (unconfirmedPlan != null && unconfirmedPlan != plan) {
        final pending = await UnconfirmedPurchaseMemory.isPending(userId!);
        return SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.otherPlanUnconfirmed,
          errorCode: pending ? PurchasesErrorCode.paymentPendingError : null,
        );
      }

      final result = await StoreCheckout.run(
        account: userId,
        product: _checkoutProduct(plan),
        action: 'buy',
        stillCurrent: () =>
            generation == _sessionGeneration && _userId == userId,
        onError: (e) => day != null && _receiptConflict(storeErrorCode(e))
            ? 'unknown'
            : storeCheckoutError(e),
        open: () async {
          if (day != null &&
              (await Purchases.appUserID != userId ||
                  generation != _sessionGeneration ||
                  _userId != userId ||
                  (SupabaseService.currentUserId != null &&
                      SupabaseService.currentUserId != userId))) {
            throw const CheckoutBlocked('unavailable');
          }
          storeOpened = true;
          return Purchases.purchase(params);
        },
      );
      if (generation != _sessionGeneration) {
        return const SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.failed);
      }
      final customerInfo = result.customerInfo;
      final active = day != null || _storePass(customerInfo)
          ? await _verifiedPass(generation)
          : SubscriptionEntitlements.isPremiumActive(customerInfo);
      if (generation != _sessionGeneration) {
        return const SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.failed);
      }
      _isSubscribed = active;
      _customerInfo = customerInfo;
      if (userId != null) {
        if (_isSubscribed) {
          await UnconfirmedPurchaseMemory.clear(userId);
        } else {
          // Charged, but RevenueCat has not granted Premium yet.
          await UnconfirmedPurchaseMemory.remember(userId, plan, pending: true);
        }
      }
      return SubscriptionPurchaseResult(
        outcome: _isSubscribed
            ? SubscriptionPurchaseOutcome.purchased
            : SubscriptionPurchaseOutcome.entitlementPending,
        customerInfo: customerInfo,
      );
    } on CheckoutBlocked catch (error) {
      return _blocked(error);
    } on PlatformException catch (error) {
      if (generation != _sessionGeneration) {
        return const SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.failed);
      }
      final code = storeErrorCode(error);
      if (storeOpened &&
          plan == SubscriptionPlan.dayPass &&
          userId != null &&
          _receiptConflict(code)) {
        final verified = await _verifiedPass(generation, wait: true);
        if (generation != _sessionGeneration) {
          return const SubscriptionPurchaseResult(
              outcome: SubscriptionPurchaseOutcome.failed);
        }
        _isSubscribed = verified;
        if (verified) {
          await UnconfirmedPurchaseMemory.clear(userId);
          return const SubscriptionPurchaseResult(
              outcome: SubscriptionPurchaseOutcome.purchased);
        }
        await UnconfirmedPurchaseMemory.remember(userId, plan, pending: false);
        return SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.unconfirmed, errorCode: code);
      }
      var outcome = classifySubscriptionPurchaseError(code);
      if (storeOpened &&
          outcome == SubscriptionPurchaseOutcome.failed &&
          unconfirmedPurchaseErrorCodes.contains(code)) {
        outcome = SubscriptionPurchaseOutcome.unconfirmed;
      }
      if (userId != null &&
          (outcome == SubscriptionPurchaseOutcome.pending ||
              outcome == SubscriptionPurchaseOutcome.unconfirmed)) {
        await UnconfirmedPurchaseMemory.remember(userId, plan,
            pending: outcome == SubscriptionPurchaseOutcome.pending);
      }
      CustomerInfo? customerInfo;
      if (outcome == SubscriptionPurchaseOutcome.alreadyPurchased) {
        try {
          customerInfo = await Purchases.getCustomerInfo();
          if (generation != _sessionGeneration) {
            return const SubscriptionPurchaseResult(
                outcome: SubscriptionPurchaseOutcome.failed);
          }
          final active = _storePass(customerInfo)
              ? await _verifiedPass(generation)
              : SubscriptionEntitlements.isPremiumActive(customerInfo);
          if (generation != _sessionGeneration) {
            return const SubscriptionPurchaseResult(
                outcome: SubscriptionPurchaseOutcome.failed);
          }
          _customerInfo = customerInfo;
          _isSubscribed = active;
          if (_isSubscribed && userId != null) {
            await UnconfirmedPurchaseMemory.clear(userId);
          }
        } catch (refreshError) {
          debugPrint(
            '[SubscriptionService] Existing purchase refresh error: '
            '$refreshError',
          );
        }
      }
      debugPrint('[SubscriptionService] Purchase error ($code): $error');
      return SubscriptionPurchaseResult(
        outcome: outcome,
        customerInfo: customerInfo,
        errorCode: code,
      );
    } catch (error) {
      debugPrint('[SubscriptionService] Purchase error: $error');
      if (!storeOpened || generation != _sessionGeneration) {
        return const SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.failed,
        );
      }
      if (userId != null) {
        await UnconfirmedPurchaseMemory.remember(userId, plan, pending: false);
      }
      return const SubscriptionPurchaseResult(
        outcome: SubscriptionPurchaseOutcome.unconfirmed,
      );
    }
  }

  /// Switches an active Google Play plan to [to] (see [PlanSwitch] for how
  /// each direction is charged). Premium stays on throughout: the old plan
  /// is replaced, never cancelled first.
  Future<SubscriptionPurchaseResult> changePlan({
    required SubscriptionPlan to,
  }) async {
    final generation = _sessionGeneration;
    final userId = _userId;
    const stale =
        SubscriptionPurchaseResult(outcome: SubscriptionPurchaseOutcome.failed);
    var storeOpened = false;
    try {
      Offering? offering = _activeOffering;
      if (offering == null) {
        final offerings = await Purchases.syncAttributesAndOfferingsIfNeeded();
        if (generation != _sessionGeneration) return stale;
        offering = _selectOffering(offerings);
      }
      if (to == SubscriptionPlan.dayPass) {
        return const SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.noPlanToChange);
      }
      final package = switch (to) {
        SubscriptionPlan.dayPass => null,
        SubscriptionPlan.monthly => offering?.monthly,
        SubscriptionPlan.threeMonth => offering?.threeMonth,
      };
      if (package == null) throw Exception('Package not available');

      // The plan being replaced must be the one Play has now, not a cached
      // or stale answer.
      await Purchases.invalidateCustomerInfoCache();
      final current = await Purchases.getCustomerInfo();
      if (generation != _sessionGeneration) return stale;
      _customerInfo = current;
      final premium = SubscriptionEntitlements.activePremium(current);
      final currentPlan = PlanSwitch.planOf(premium?.productIdentifier);
      if (premium == null ||
          currentPlan == null ||
          currentPlan == SubscriptionPlan.dayPass ||
          premium.store != Store.playStore) {
        return SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.noPlanToChange,
          customerInfo: current,
        );
      }
      if (currentPlan == to) {
        return SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.samePlan,
          customerInfo: current,
        );
      }
      // A failed renewal must be fixed first; switching would not fix it.
      if (premium.billingIssueDetectedAt != null) {
        return SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.billingIssue,
          customerInfo: current,
        );
      }
      if (userId != null) {
        final booked = await ScheduledPlanChangeMemory.read(userId,
            currentPlan: currentPlan);
        if (generation != _sessionGeneration) return stale;
        if (booked != null && booked.plan == to) {
          return SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.planChangeScheduled,
            customerInfo: current,
          );
        }
        // An earlier switch or purchase whose result is still unknown. One
        // for the plan the member is on now has settled.
        final unconfirmed = await UnconfirmedPurchaseMemory.plan(userId);
        if (unconfirmed == currentPlan) {
          await UnconfirmedPurchaseMemory.clear(userId);
        } else if (unconfirmed != null) {
          final pending = await UnconfirmedPurchaseMemory.isPending(userId);
          return SubscriptionPurchaseResult(
            outcome: SubscriptionPurchaseOutcome.otherPlanUnconfirmed,
            errorCode: pending ? PurchasesErrorCode.paymentPendingError : null,
          );
        }
      }

      final result = await StoreCheckout.run(
        account: userId,
        product: _checkoutProduct(to),
        action: 'switch',
        deferred: !PlanSwitch.takesEffectNow(to),
        stillCurrent: () =>
            generation == _sessionGeneration && _userId == userId,
        onError: storeCheckoutError,
        open: () {
          storeOpened = true;
          return Purchases.purchase(PurchaseParams.package(
            package,
            productChangeInfo: StoreProductChangeInfo(
              // RevenueCat wants the subscription ID; it strips a base plan
              // from a deferred change anyway.
              PlanSwitch.subscriptionIdOf(premium.productIdentifier),
              replacementMode: PlanSwitch.modeFor(to),
            ),
          ));
        },
      );
      if (generation != _sessionGeneration) return stale;
      final info = result.customerInfo;
      _customerInfo = info;
      _isSubscribed =
          !_storePass(info) && SubscriptionEntitlements.isPremiumActive(info);
      final nowOn = PlanSwitch.planOf(
          SubscriptionEntitlements.activePremium(info)?.productIdentifier);

      if (!PlanSwitch.takesEffectNow(to)) {
        // Play keeps the current plan to its period end, then renews as
        // the new one.
        final startsAt = DateTime.tryParse(premium.expirationDate ?? '');
        if (userId != null && startsAt != null) {
          await ScheduledPlanChangeMemory.remember(userId, to, startsAt);
        }
        return SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.planChangeScheduled,
          customerInfo: info,
        );
      }
      if (nowOn == to) {
        if (userId != null) {
          await UnconfirmedPurchaseMemory.clear(userId);
          await ScheduledPlanChangeMemory.clear(userId);
        }
        return SubscriptionPurchaseResult(
          outcome: SubscriptionPurchaseOutcome.planChanged,
          customerInfo: info,
        );
      }
      // Charged, but RevenueCat has not moved the plan over yet.
      if (userId != null) {
        await UnconfirmedPurchaseMemory.remember(userId, to, pending: true);
      }
      return SubscriptionPurchaseResult(
        outcome: SubscriptionPurchaseOutcome.entitlementPending,
        customerInfo: info,
      );
    } on CheckoutBlocked catch (error) {
      return _blocked(error);
    } on PlatformException catch (error) {
      if (generation != _sessionGeneration) return stale;
      final code = storeErrorCode(error);
      var outcome = classifySubscriptionPurchaseError(code);
      if (storeOpened &&
          outcome == SubscriptionPurchaseOutcome.failed &&
          unconfirmedPurchaseErrorCodes.contains(code)) {
        outcome = SubscriptionPurchaseOutcome.unconfirmed;
      }
      if (userId != null &&
          (outcome == SubscriptionPurchaseOutcome.pending ||
              outcome == SubscriptionPurchaseOutcome.unconfirmed)) {
        await UnconfirmedPurchaseMemory.remember(userId, to,
            pending: outcome == SubscriptionPurchaseOutcome.pending);
      }
      debugPrint('[SubscriptionService] Plan change error ($code): $error');
      return SubscriptionPurchaseResult(outcome: outcome, errorCode: code);
    } catch (error) {
      debugPrint('[SubscriptionService] Plan change error: $error');
      if (!storeOpened || generation != _sessionGeneration) return stale;
      if (userId != null) {
        await UnconfirmedPurchaseMemory.remember(userId, to, pending: false);
      }
      return const SubscriptionPurchaseResult(
        outcome: SubscriptionPurchaseOutcome.unconfirmed,
      );
    }
  }

  Future<bool> restorePurchases() async {
    final generation = _sessionGeneration;
    final userId = _userId;
    try {
      CustomerInfo? info;
      try {
        info = await Purchases.restorePurchases();
      } on PlatformException catch (error) {
        if (!_receiptConflict(storeErrorCode(error)) ||
            !await _verifiedPass(generation)) {
          rethrow;
        }
      }
      if (generation != _sessionGeneration) return false;
      final active = info == null ||
          (!_storePass(info) &&
              SubscriptionEntitlements.isPremiumActive(info)) ||
          await _verifiedPass(generation);
      if (generation != _sessionGeneration) return false;
      _customerInfo = info;
      _isSubscribed = active;
      // A restore re-sends every Play purchase, so a lost result is settled
      // either way. A payment Play still holds as pending is not included.
      if (userId != null) {
        await UnconfirmedPurchaseMemory.clear(userId,
            keepPending: !_isSubscribed);
      }
      return _isSubscribed;
    } catch (e) {
      debugPrint('[SubscriptionService] Restore error: ${e.runtimeType}');
      rethrow;
    }
  }

  void dispose() {
    clearUser();
    _pricingController.close();
  }

  /// Clears all user-derived pricing and entitlement snapshots on account
  /// change. RevenueCat identity ownership remains in SubscriptionCubit.
  void clearUser() {
    _sessionGeneration++;
    _retryTimer?.cancel();
    _retryCount = 0;
    _countryCode = null;
    _pricingTier = null;
    _userId = null;
    _activeOffering = null;
    _customerInfo = null;
    _isSubscribed = false;
    _currentPricing = null;
  }

  Future<void> _refreshPricing() async {
    final generation = _sessionGeneration;
    try {
      final offerings = await Purchases.syncAttributesAndOfferingsIfNeeded();
      if (generation != _sessionGeneration) return;
      final offering = _selectOffering(offerings);
      if (offering == null) {
        debugPrint('[SubscriptionService] No offering configured.');
        _setPricingUnavailable();
        _scheduleRetry();
        return;
      }
      _activeOffering = offering;

      final monthlyPackage = offering.monthly;
      final threeMonthPackage = offering.threeMonth;
      if (monthlyPackage == null || threeMonthPackage == null) {
        debugPrint(
          '[SubscriptionService] Missing monthly/three-month package.',
        );
        _setPricingUnavailable();
        _scheduleRetry();
        return;
      }

      _currentPricing = DisplayPricing.fromPackages(
        dayPass: DayPass.fromOffering(offering, _countryCode),
        monthlyPackage: monthlyPackage,
        threeMonthPackage: threeMonthPackage,
        countryCode: _countryCode,
        pricingTier: _pricingTier,
        offeringId: offering.identifier,
      );
      _pricingController.add(_currentPricing!);

      _retryTimer?.cancel();
      _retryCount = 0;

      debugPrint(
        '[SubscriptionService] Pricing loaded: '
        '${_currentPricing!.monthlyPrice}/mo, '
        '${_currentPricing!.threeMonthPrice}/3mo, '
        'offering=${offering.identifier}, '
        'country=${_countryCode ?? "store"}, '
        'tier=${_pricingTier ?? "default"}',
      );
    } catch (e) {
      debugPrint('[SubscriptionService] Offerings fetch error: $e');
      if (generation != _sessionGeneration) return;
      _setPricingUnavailable();
      _scheduleRetry();
    }
  }

  void _setPricingUnavailable() {
    _activeOffering = null;
    _currentPricing = DisplayPricing.unavailable();
    _pricingController.add(_currentPricing!);
  }

  void _scheduleRetry() {
    if (_retryCount >= _maxRetries) return;
    _retryTimer?.cancel();
    _retryCount++;
    _retryTimer = Timer(_retryInterval, _refreshPricing);
  }

  Offering? _selectOffering(Offerings offerings) {
    if (kDebugMode && const bool.fromEnvironment('SILARAH_LICENSE_DAY_PASS')) {
      const ref = String.fromEnvironment('SILARAH_MEMBER_STAGING_REF');
      if (ref.isEmpty ||
          AppConfig.supabaseUrl != 'https://$ref.supabase.co' ||
          !const bool.fromEnvironment('SILARAH_INDIA_PILOT') ||
          const bool.fromEnvironment('SILARAH_PREVIEW_DAY_PASS') ||
          !AppConfig.revenueCatAndroidKey.startsWith('goog_') ||
          AppConfig.revenueCatTestKey.isNotEmpty) {
        return null;
      }
      return DayPass.licenseOffering(offerings, _countryCode);
    }
    final country = _countryCode?.toLowerCase();
    final tier = _pricingTier?.toLowerCase();
    final candidates = <String>[
      if (country != null) 'country_$country',
      if (country != null) 'silarah_$country',
      if (country != null) country,
      if (tier != null) 'tier_$tier',
      if (tier != null) 'silarah_$tier',
      if (tier != null) tier,
    ];

    for (final id in candidates) {
      final offering = offerings.getOffering(id);
      if (offering != null && offering.identifier != DayPass.qaOfferingId) {
        return offering;
      }
    }
    final current = offerings.current;
    return current?.identifier == DayPass.qaOfferingId ? null : current;
  }

  Future<void> _syncSubscriberAttributes(String userId, int generation) async {
    final context = await _loadPricingContext(userId);
    if (generation != _sessionGeneration) return;
    _countryCode = context.countryCode;
    _pricingTier = context.pricingTier;

    final attributes = <String, String>{
      if (_countryCode != null) 'country_code': _countryCode!,
      if (_pricingTier != null) 'pricing_tier': _pricingTier!,
    };
    if (attributes.isNotEmpty) {
      await Purchases.setAttributes(attributes);
    }
    if (generation != _sessionGeneration) return;
    if (context.email != null && context.email!.isNotEmpty) {
      await Purchases.setEmail(context.email!);
    }
  }

  Future<_PricingContext> _loadPricingContext(String userId) async {
    String? countryCode;
    String? email;
    String? pricingTier;

    if (SupabaseService.isInitialized) {
      try {
        final user = await MyAccountSnapshot.instance.user(userId);
        countryCode = (user?['country_code'] as String?)?.toUpperCase();
        email = user?['email'] as String?;
      } catch (e) {
        debugPrint('[SubscriptionService] user context error: $e');
      }

      if (countryCode == null || countryCode.isEmpty) {
        try {
          final profile = await MyAccountSnapshot.instance.profile(userId);
          countryCode = (profile?['country_code'] as String?)?.toUpperCase();
        } catch (e) {
          debugPrint('[SubscriptionService] profile context error: $e');
        }
      }

      if (countryCode != null && countryCode.isNotEmpty) {
        pricingTier = await _loadPricingTier(countryCode);
      }
    }

    if (countryCode == null || countryCode.isEmpty) {
      final prefs = await SharedPreferences.getInstance();
      countryCode = prefs.getString('user_country_code')?.toUpperCase();
    }

    return _PricingContext(
      countryCode: countryCode,
      pricingTier: pricingTier,
      email: email,
    );
  }

  Future<String?> _loadPricingTier(String countryCode) async {
    try {
      final row = await SupabaseService.client
          .from('countries')
          .select('pricing_tier')
          .eq('iso_code', countryCode)
          .maybeSingle();
      return row?['pricing_tier'] as String?;
    } catch (e) {
      debugPrint('[SubscriptionService] pricing tier lookup error: $e');
      return null;
    }
  }
}

class _PricingContext {
  const _PricingContext({
    this.countryCode,
    this.pricingTier,
    this.email,
  });

  final String? countryCode;
  final String? pricingTier;
  final String? email;
}

/// Google Play formats ₹299 as "₹299.00". Drop zero minor units so whole
/// prices read as "₹299"; any real paise ("₹299.50") is kept as-is.
String wholePriceLabel(String storePrice) =>
    storePrice.replaceFirst(RegExp(r'([.,])00(?!\d)'), '');
