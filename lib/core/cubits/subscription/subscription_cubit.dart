// SILARAH - Subscription Cubit
// Production RevenueCat flow only.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

import '../../services/my_account_snapshot.dart';
import '../../services/subscription_service.dart';
import '../../services/supabase_service.dart';
import 'subscription_state.dart';

class SubscriptionCubit extends Cubit<SubscriptionState> {
  SubscriptionCubit() : super(const SubscriptionState());

  static const dayPassProductId = DayPass.sku;
  static const monthlyProductId = 'silarah_monthly';
  static const threeMonthProductId = 'silarah_three_month';

  StreamSubscription<DisplayPricing>? _pricingSub;
  int _entitlementRefreshId = 0;
  CustomerInfoUpdateListener? _customerInfoListener;
  Timer? _expiryTimer;
  Future<void> _identityInFlight = Future<void>.value();
  int _sessionGeneration = 0;
  String? _loggedInUserId;
  bool _storeIdentityReady = false;
  bool _purchaseRequested = false;

  Future<void> initialize() async {
    if (isClosed || _pricingSub != null) return;
    emit(state.copyWith(isLoading: true));

    if (!SupabaseService.isInitialized) {
      emit(state.copyWith(
        isLoading: false,
        error: 'Subscriptions are not configured. Please try again later.',
      ));
      return;
    }

    _pricingSub = SubscriptionService.instance.pricingStream.listen((_) {
      if (!isClosed) emit(state.copyWith(isLoading: false));
    });

    if (!isClosed) emit(state.copyWith(isLoading: false));
  }

  Future<void> loginUser(String userId) async {
    if (!SupabaseService.isInitialized || isClosed) return;
    clear();
    final generation = _sessionGeneration;
    _loggedInUserId = userId;
    emit(state.copyWith(isLoading: true));

    // The native SDK has one identity. Keep login/logout ordered even when
    // an account changes while a previous native request is still pending.
    await _withStoreIdentity(() => _loginUser(userId, generation));
  }

  Future<T> _withStoreIdentity<T>(Future<T> Function() operation) {
    final pending = _identityInFlight.then((_) => operation());
    _identityInFlight =
        pending.then<void>((_) {}, onError: (Object error, StackTrace stack) {
      debugPrint('[SubscriptionCubit] Store operation error: $error');
    });
    return pending;
  }

  bool _isCurrentSession(int generation) =>
      !isClosed && generation == _sessionGeneration && _loggedInUserId != null;

  Future<void> _loginUser(String userId, int generation) async {
    if (!_isCurrentSession(generation)) return;

    CustomerInfo? customerInfo;
    try {
      await Purchases.logIn(userId);
      if (!_isCurrentSession(generation)) return;
      _storeIdentityReady = true;
      customerInfo = await Purchases.getCustomerInfo();
      if (!_isCurrentSession(generation)) return;

      await SubscriptionService.instance.initialize(userId: userId);
    } catch (e) {
      debugPrint('[SubscriptionCubit] RevenueCat login error: $e');
      // Store sign-in failed, but prices do not depend on the identity. Load
      // them anyway (or mark them unavailable with a retry) so the Premium
      // screen never waits on a spinner forever. No subscriber attributes
      // are written: the store identity is not this member's yet.
      if (_isCurrentSession(generation)) {
        unawaited(SubscriptionService.instance.retryPricing());
      }
    }

    // Supabase is authoritative for promotional grants. This runs even when
    // RevenueCat is unavailable so a valid referral reward never shows a
    // paywall merely because the store SDK is offline.
    await _refreshEffectiveEntitlement(customerInfo,
        generation: generation, isLoading: false, allowRecent: true);

    if (_storeIdentityReady && _isCurrentSession(generation)) {
      _customerInfoListener = (_) {
        if (!_isCurrentSession(generation)) return;
        // Listener registration replays a cached native event, which may
        // belong to the previous account. Read the current SDK identity.
        // RevenueCat answers for store purchases, so the server's grant
        // read moments ago at login is still current.
        unawaited(refreshEntitlement(allowRecent: true));
      };
      Purchases.addCustomerInfoUpdateListener(_customerInfoListener!);
    }
  }

  Future<bool> purchase(String productId) async {
    // Purchases queue behind store identity work, so a second tap would run
    // after the first finished and see no loading state. Refuse it here.
    if (_purchaseRequested) return false;
    _purchaseRequested = true;
    final generation = _sessionGeneration;
    try {
      return await _withStoreIdentity(() => _purchase(productId, generation));
    } finally {
      _purchaseRequested = false;
    }
  }

  Future<bool> _purchase(String productId, int generation) async {
    if (!_isCurrentSession(generation)) return false;
    // A second tap while the store sheet is opening must not start another
    // purchase flow.
    if (state.isLoading) return false;
    if (state.hasPaidPremium) {
      emit(state.copyWith(
        error:
            'Your Premium subscription is already active. Manage or change plans in Google Play.',
      ));
      return false;
    }
    if (!_storeIdentityReady) {
      await _loginUser(_loggedInUserId!, generation);
      if (!_isCurrentSession(generation)) return false;
      if (!_storeIdentityReady) {
        emit(state.copyWith(
            isLoading: false,
            error: _purchaseErrorMessage(PurchasesErrorCode.networkError)));
        return false;
      }
    }
    if (state.isReferralOnly) {
      emit(state.copyWith(
        isLoading: false,
        error:
            'Your free referral Premium is active. Plans become available after it ends so no free time is wasted.',
      ));
      return false;
    }
    if (state.isTestOnly) {
      emit(state.copyWith(
        isLoading: false,
        error:
            'You can choose a paid plan once your complimentary access ends.',
      ));
      return false;
    }

    emit(state.copyWith(isLoading: true, clearError: true));

    if (!SupabaseService.isInitialized) {
      emit(state.copyWith(
        isLoading: false,
        error: 'Subscriptions are not configured. Please try again later.',
      ));
      return false;
    }

    try {
      final plan = switch (productId) {
        dayPassProductId => SubscriptionPlan.dayPass,
        threeMonthProductId => SubscriptionPlan.threeMonth,
        monthlyProductId => SubscriptionPlan.monthly,
        _ => null,
      };
      if (plan == null) {
        emit(state.copyWith(
            isLoading: false, error: 'Plans are not available right now.'));
        return false;
      }
      final purchase = await SubscriptionService.instance.purchase(plan: plan);

      if (!_isCurrentSession(generation)) return false;

      if (purchase.outcome == SubscriptionPurchaseOutcome.purchased) {
        // A verified buyer can recover even if the SDK has no receipt for
        // this identity. Do not require another store call in that case.
        final info = purchase.customerInfo;
        await _refreshEffectiveEntitlement(
          info,
          generation: generation,
          isLoading: false,
          successMessage: 'JazakAllah khair - Silarah Premium is now active!',
        );
        return _isCurrentSession(generation) && state.isSubscribed;
      }

      if (purchase.outcome == SubscriptionPurchaseOutcome.alreadyPurchased) {
        final info = purchase.customerInfo ?? await Purchases.getCustomerInfo();
        if (SubscriptionEntitlements.isPremiumActive(info)) {
          await _refreshEffectiveEntitlement(
            info,
            generation: generation,
            isLoading: false,
            successMessage:
                'Your existing Silarah Premium subscription is active.',
          );
          return _isCurrentSession(generation) && state.isSubscribed;
        }
        if (!_isCurrentSession(generation)) return false;
        emit(state.copyWith(
          isLoading: false,
          error:
              'Google Play reports this plan is already owned. Use Restore Purchase to refresh access.',
        ));
        return false;
      }

      if (purchase.outcome == SubscriptionPurchaseOutcome.cancelled) {
        emit(state.copyWith(
          isLoading: false,
          clearError: true,
          clearSuccess: true,
        ));
        return false;
      }

      if (purchase.outcome == SubscriptionPurchaseOutcome.pending) {
        emit(state.copyWith(
          isLoading: false,
          clearError: true,
          successMessage:
              'Payment is pending. Premium will activate automatically after Google Play confirms it.',
        ));
        return false;
      }

      if (purchase.outcome == SubscriptionPurchaseOutcome.entitlementPending) {
        if (plan == SubscriptionPlan.dayPass) {
          unawaited(_retryDayPass(generation));
        }
        emit(state.copyWith(
          isLoading: false,
          clearError: true,
          successMessage:
              'Google Play accepted the purchase. Premium is syncing now; use Restore Purchase if it does not appear shortly.',
        ));
        return false;
      }

      if (plan == SubscriptionPlan.dayPass &&
          purchase.outcome == SubscriptionPurchaseOutcome.unconfirmed) {
        unawaited(_retryDayPass(generation));
      }
      final message = switch (purchase.outcome) {
        SubscriptionPurchaseOutcome.unconfirmed =>
          'The connection dropped before Google Play confirmed. If you were charged, Premium switches on automatically once you are back online. Please tap Restore Purchase rather than paying again.',
        SubscriptionPurchaseOutcome.otherPlanUnconfirmed
            when purchase.errorCode == PurchasesErrorCode.paymentPendingError =>
          _pendingPaymentMessage,
        SubscriptionPurchaseOutcome.otherPlanUnconfirmed =>
          'Your last Google Play payment has not been confirmed yet. To avoid paying twice, wait for it to finish or tap Restore Purchase before choosing a different plan.',
        SubscriptionPurchaseOutcome.billingIssue =>
          _renewalPaymentFailedMessage,
        _ => _purchaseErrorMessage(purchase.errorCode),
      };
      emit(state.copyWith(isLoading: false, error: message));
      return false;
    } catch (e) {
      debugPrint('[SubscriptionCubit] Purchase error: $e');
      if (_isCurrentSession(generation)) {
        emit(state.copyWith(
          isLoading: false,
          error: 'Purchase failed. Please check your connection and try again.',
        ));
      }
      return false;
    }
  }

  /// Switches the active Google Play plan. Monthly to 3 months takes effect
  /// now; 3 months to monthly is booked for the next renewal.
  Future<bool> changePlan(SubscriptionPlan to) async {
    if (_purchaseRequested) return false;
    _purchaseRequested = true;
    final generation = _sessionGeneration;
    try {
      return await _withStoreIdentity(() => _changePlan(to, generation));
    } finally {
      _purchaseRequested = false;
    }
  }

  Future<bool> _changePlan(SubscriptionPlan to, int generation) async {
    if (!_isCurrentSession(generation) || state.isLoading) return false;
    if (!_storeIdentityReady) {
      await _loginUser(_loggedInUserId!, generation);
      if (!_isCurrentSession(generation)) return false;
      if (!_storeIdentityReady) {
        emit(state.copyWith(
            isLoading: false,
            error: _purchaseErrorMessage(PurchasesErrorCode.networkError)));
        return false;
      }
    }
    if (!state.hasPaidPremium ||
        state.isDayPass ||
        to == SubscriptionPlan.dayPass) {
      emit(state.copyWith(isLoading: false, error: _noPlanToChangeMessage));
      return false;
    }

    emit(state.copyWith(isLoading: true, clearError: true));
    try {
      final result = await SubscriptionService.instance.changePlan(to: to);
      if (!_isCurrentSession(generation)) return false;

      Future<void> refresh(String? message) async =>
          _refreshEffectiveEntitlement(
            result.customerInfo ?? await Purchases.getCustomerInfo(),
            generation: generation,
            isLoading: false,
            successMessage: message,
          );

      switch (result.outcome) {
        case SubscriptionPurchaseOutcome.planChanged:
          await refresh(
              'Switched to the 3-month plan. The unused days of your monthly plan were added on.');
          return _isCurrentSession(generation);
        case SubscriptionPurchaseOutcome.planChangeScheduled:
          await refresh(
              'Plan change booked. Your 3-month plan runs to its end date, then renews as monthly. Nothing was charged today.');
          return _isCurrentSession(generation);
        case SubscriptionPurchaseOutcome.samePlan:
          await refresh('You are already on this plan.');
          return false;
        case SubscriptionPurchaseOutcome.cancelled:
          emit(state.copyWith(isLoading: false, clearError: true));
          return false;
        case SubscriptionPurchaseOutcome.noPlanToChange:
          await refresh(null);
          if (_isCurrentSession(generation)) {
            emit(state.copyWith(error: _noPlanToChangeMessage));
          }
          return false;
        default:
          break;
      }

      final message = switch (result.outcome) {
        SubscriptionPurchaseOutcome.pending =>
          'Payment is pending. Your plan switches after Google Play confirms it, and your current plan stays active until then.',
        SubscriptionPurchaseOutcome.entitlementPending ||
        SubscriptionPurchaseOutcome.unconfirmed =>
          _switchUnconfirmedMessage,
        SubscriptionPurchaseOutcome.otherPlanUnconfirmed
            when result.errorCode == PurchasesErrorCode.paymentPendingError =>
          _pendingPaymentMessage,
        SubscriptionPurchaseOutcome.otherPlanUnconfirmed =>
          _switchUnconfirmedMessage,
        SubscriptionPurchaseOutcome.billingIssue =>
          _renewalPaymentFailedMessage,
        _ => _purchaseErrorMessage(result.errorCode),
      };
      emit(state.copyWith(isLoading: false, error: message));
      return false;
    } catch (e) {
      debugPrint('[SubscriptionCubit] Plan change error: $e');
      if (_isCurrentSession(generation)) {
        emit(state.copyWith(
          isLoading: false,
          error: _purchaseErrorMessage(PurchasesErrorCode.networkError),
        ));
      }
      return false;
    }
  }

  static const _noPlanToChangeMessage =
      'Plan switching needs an active Google Play subscription on this account. Please try again in a moment.';

  static const _switchUnconfirmedMessage =
      'Google Play has not confirmed the switch yet. Your current plan stays active. Please check again in a few minutes rather than switching twice.';

  static const _renewalPaymentFailedMessage =
      'Your Premium renewal payment did not go through. Update your payment method in Google Play to restore Premium without paying twice.';

  static const _pendingPaymentMessage =
      'Your Google Play payment is still pending. Premium switches on automatically once Google Play confirms it. To avoid paying twice, other plans stay paused until then, or for up to 3 days.';

  String _purchaseErrorMessage(PurchasesErrorCode? code) {
    return switch (code) {
      PurchasesErrorCode.networkError =>
        'A secure connection could not be made. Check your internet and try again.',
      PurchasesErrorCode.storeProblemError =>
        'Google Play could not complete the request. No access was changed; please try again shortly.',
      PurchasesErrorCode.purchaseNotAllowedError ||
      PurchasesErrorCode.insufficientPermissionsError =>
        'Purchases are not available for this Google Play account or device.',
      PurchasesErrorCode.productNotAvailableForPurchaseError ||
      PurchasesErrorCode.configurationError ||
      PurchasesErrorCode.invalidCredentialsError =>
        'This plan is not available right now. Please contact Silarah Support.',
      PurchasesErrorCode.receiptAlreadyInUseError ||
      PurchasesErrorCode.receiptInUseByOtherSubscriberError =>
        'This Google Play subscription belongs to another Silarah account. Sign in to that account or contact Silarah Support.',
      PurchasesErrorCode.operationAlreadyInProgressError =>
        'A purchase is already in progress. Complete it in Google Play, then return to Silarah.',
      _ => 'The purchase was not completed. Please try again.',
    };
  }

  Future<void> restore() async {
    final generation = _sessionGeneration;
    await _withStoreIdentity(() => _restore(generation));
  }

  Future<void> _restore(int generation) async {
    if (!_isCurrentSession(generation)) return;
    if (!_storeIdentityReady) {
      await _loginUser(_loggedInUserId!, generation);
      if (!_isCurrentSession(generation)) return;
      if (!_storeIdentityReady) {
        emit(state.copyWith(
            isLoading: false,
            error: _purchaseErrorMessage(PurchasesErrorCode.networkError)));
        return;
      }
    }
    emit(state.copyWith(isLoading: true, clearError: true));

    if (!SupabaseService.isInitialized) {
      emit(state.copyWith(
        isLoading: false,
        error: 'Subscriptions are not configured. Please try again later.',
      ));
      return;
    }

    try {
      final success = await SubscriptionService.instance.restorePurchases();

      if (!_isCurrentSession(generation)) return;

      if (success) {
        final info = SubscriptionService.instance.customerInfo;
        await _refreshEffectiveEntitlement(
          info,
          generation: generation,
          isLoading: false,
          successMessage: 'Alhamdulillah! Your subscription has been restored.',
        );
      } else {
        // Play holds a pending payment outside the purchases a restore
        // returns; "nothing found" would invite paying again.
        final pending =
            await UnconfirmedPurchaseMemory.isPending(_loggedInUserId!);
        final onHold = SubscriptionEntitlements.isOnAccountHold(
          await Purchases.getCustomerInfo(),
        );
        if (!_isCurrentSession(generation)) return;
        emit(state.copyWith(
          isLoading: false,
          error: onHold
              ? _renewalPaymentFailedMessage
              : pending
                  ? _pendingPaymentMessage
                  : 'No previous purchases found for this account.',
        ));
      }
    } catch (e) {
      debugPrint('[SubscriptionCubit] Restore error: $e');
      if (_isCurrentSession(generation)) {
        final code = e is PlatformException ? storeErrorCode(e) : null;
        // Retrying cannot help when the purchase is tied to another member.
        final ownedElsewhere =
            code == PurchasesErrorCode.receiptAlreadyInUseError ||
                code == PurchasesErrorCode.receiptInUseByOtherSubscriberError;
        emit(state.copyWith(
          isLoading: false,
          error: ownedElsewhere
              ? _purchaseErrorMessage(code)
              : 'Restore failed. Please try again.',
        ));
      }
    }
  }

  void clearMessages() {
    emit(state.copyWith(clearError: true, clearSuccess: true));
  }

  /// Refreshes paid and promotional access without requiring a new login.
  /// Referral rewards can arrive while the app is already open, so login-only
  /// entitlement hydration is not sufficient.
  ///
  /// [allowRecent] lets routine reconciliation (resume, reconnect) reuse a
  /// server grant read in the last 30 seconds. Purchases, restores,
  /// referral rewards and user-initiated refreshes always ask the server.
  Future<void> refreshEntitlement({
    bool showLoading = false,
    bool allowRecent = false,
  }) async {
    if (!SupabaseService.isInitialized) return;
    final generation = _sessionGeneration;
    await _identityInFlight;
    if (!_isCurrentSession(generation)) return;
    if (!_storeIdentityReady) {
      final userId = _loggedInUserId!;
      await _withStoreIdentity(() => _loginUser(userId, generation));
      return;
    }
    if (showLoading && !isClosed) emit(state.copyWith(isLoading: true));

    CustomerInfo? customerInfo;
    try {
      customerInfo = await Purchases.getCustomerInfo();
    } catch (e) {
      debugPrint('[SubscriptionCubit] RevenueCat refresh error: $e');
    }
    await _refreshEffectiveEntitlement(customerInfo,
        generation: generation, isLoading: false, allowRecent: allowRecent);
  }

  void clear() {
    _sessionGeneration++;
    _entitlementRefreshId++;
    _expiryTimer?.cancel();
    _detachCustomerInfoListener();
    _loggedInUserId = null;
    _storeIdentityReady = false;
    SubscriptionService.instance.clearUser();
    if (!isClosed) emit(const SubscriptionState());
  }

  Future<void> logoutUser() {
    clear();
    return _withStoreIdentity(_performRevenueCatLogout);
  }

  Future<void> _performRevenueCatLogout() async {
    try {
      await Purchases.logOut();
    } catch (error) {
      // Logging out an already-anonymous RevenueCat identity is harmless.
      debugPrint('[SubscriptionCubit] RevenueCat logout skipped: $error');
    }
  }

  void _detachCustomerInfoListener() {
    final listener = _customerInfoListener;
    if (listener == null) return;
    Purchases.removeCustomerInfoUpdateListener(listener);
    _customerInfoListener = null;
  }

  Future<void> _refreshEffectiveEntitlement(
    CustomerInfo? customerInfo, {
    required int generation,
    bool? isLoading,
    String? successMessage,
    bool allowRecent = false,
  }) async {
    if (!_isCurrentSession(generation)) return;
    final refreshId = ++_entitlementRefreshId;
    final storePremium = customerInfo != null &&
            SubscriptionEntitlements.isPremiumActive(customerInfo)
        ? SubscriptionEntitlements.activePremium(customerInfo)
        : null;
    // A prepaid pass must have a live server receipt. A cached store
    // entitlement alone must never revive a refunded or expired pass.
    final storePlan = PlanSwitch.planOf(storePremium?.productIdentifier);
    final storeDay = storePlan == SubscriptionPlan.dayPass;
    final revenueCatActive = storePremium != null && !storeDay;
    final revenueCatExpiry = storePremium == null || storeDay
        ? null
        : DateTime.tryParse(storePremium.expirationDate ?? '');

    // Without a store answer, keep the plan it last reported.
    final server =
        await _loadServerEntitlement(allowRecent: allowRecent && !storeDay);
    final day = server.isActive &&
        server.source == PremiumEntitlementSource.dayPass &&
        !revenueCatActive;
    final paidPlan = day
        ? SubscriptionPlan.dayPass
        : customerInfo == null && !state.isDayPass
            ? state.paidPlan
            : storeDay
                ? null
                : storePlan;
    final userId = _loggedInUserId;
    final booked = paidPlan == null || day || userId == null
        ? null
        : await ScheduledPlanChangeMemory.read(userId, currentPlan: paidPlan);

    if (!_isCurrentSession(generation) || refreshId != _entitlementRefreshId) {
      return;
    }

    // A transient Supabase failure must not revoke an unexpired promotional
    // entitlement already proven by the server on this session.
    if (!server.isAvailable &&
        !revenueCatActive &&
        state.isSubscribed &&
        (state.expiresAt == null || state.expiresAt!.isAfter(DateTime.now()))) {
      emit(state.copyWith(isLoading: isLoading ?? false));
      _armExpiryRefresh(state.expiresAt);
      return;
    }

    final active = revenueCatActive || server.isActive;
    final hasIndefiniteEntitlement =
        (revenueCatActive && revenueCatExpiry == null) ||
            (server.isActive && server.expiresAt == null);
    final expiry = hasIndefiniteEntitlement
        ? null
        : _laterOf(revenueCatExpiry, server.expiresAt);
    final source = _effectiveSource(
      active: active,
      revenueCatActive: revenueCatActive,
      serverSource:
          revenueCatActive && server.source == PremiumEntitlementSource.dayPass
              ? PremiumEntitlementSource.paid
              : server.source,
    );

    // Without a store answer, keep what it last said about renewal.
    final willRenew = day
        ? false
        : customerInfo == null
            ? (active ? state.willRenew : null)
            : storePremium?.willRenew;
    final paidExpiry = day
        ? server.expiresAt
        : customerInfo == null
            ? (active ? state.paidExpiresAt : null)
            : revenueCatExpiry;
    final SubscriptionStatus status;
    if (!active) {
      status = SubscriptionStatus.none;
    } else if (!storeDay && storePremium?.billingIssueDetectedAt != null) {
      // A failed renewal still inside Google Play's grace period.
      status = SubscriptionStatus.grace;
    } else {
      status = SubscriptionStatus.active;
    }

    emit(state.copyWith(
      isLoading: isLoading ?? false,
      status: status,
      source: source,
      expiresAt: expiry,
      clearExpiresAt: expiry == null,
      paidExpiresAt: paidExpiry,
      clearPaidExpiresAt: paidExpiry == null,
      willRenew: willRenew,
      clearWillRenew: willRenew == null,
      paidPlan: active ? paidPlan : null,
      clearPaidPlan: !active || paidPlan == null,
      scheduledPlan: booked?.plan,
      scheduledPlanStartsAt: booked?.startsAt,
      clearScheduledPlan: booked == null,
      successMessage: (storeDay || customerInfo == null) &&
              !active &&
              successMessage != null
          ? 'Google Play accepted the purchase. Premium is syncing now; use Restore Purchase if it does not appear shortly.'
          : successMessage,
    ));
    _armExpiryRefresh(expiry);
    if ((storeDay || customerInfo == null) &&
        !active &&
        successMessage != null) {
      // The signed webhook may arrive a few seconds after checkout.
      unawaited(_retryDayPass(generation));
    }
  }

  Future<void> _retryDayPass(int generation) async {
    for (final delay in [2, 4, 8]) {
      await Future<void>.delayed(Duration(seconds: delay));
      if (!_isCurrentSession(generation) || state.isSubscribed) return;
      await refreshEntitlement();
    }
  }

  // RevenueCat's cached copy can still read as active after its expiry date
  // (for minutes, or days offline). An expiry that is already past is
  // re-checked once a minute, not in a tight loop of server reads.
  static const _overdueExpiryRetry = Duration(minutes: 1);

  void _armExpiryRefresh(DateTime? expiresAt) {
    _expiryTimer?.cancel();
    if (expiresAt == null || _loggedInUserId == null) return;
    final delay = expiresAt.difference(DateTime.now());
    _expiryTimer = Timer(
      delay.isNegative ? _overdueExpiryRetry : delay,
      () {
        if (!isClosed && _loggedInUserId != null) {
          unawaited(_refreshAfterExpiry());
        }
      },
    );
  }

  Future<void> _refreshAfterExpiry() => refreshFromStore();

  /// Re-reads Premium after the store state changed on the server: an
  /// expiry, or a billing notification (refund, renewal, cancellation) that
  /// arrived while the app was open. RevenueCat's on-device copy can still
  /// read as active for minutes, and an active store answer would keep
  /// Premium on screen after a refund, so it is dropped first.
  Future<void> refreshFromStore() async {
    try {
      await Purchases.invalidateCustomerInfoCache();
    } catch (e) {
      debugPrint('[SubscriptionCubit] Cache invalidation skipped: $e');
    }
    await refreshEntitlement();
  }

  // Login and the listener replay at startup used to read this twice.
  static final _serverGrant = AccountScopedRead<Object?>(
    freshness: MyAccountSnapshot.freshness,
    load: (_) => SupabaseService.client.rpc('get_my_premium_entitlement'),
  );

  Future<_ServerPremiumEntitlement> _loadServerEntitlement({
    required bool allowRecent,
  }) async {
    final userId = _loggedInUserId;
    if (userId == null) return const _ServerPremiumEntitlement();
    try {
      final response = await _serverGrant.read(userId, force: !allowRecent);
      final Map<String, dynamic>? row = switch (response) {
        final List<dynamic> rows when rows.isNotEmpty =>
          Map<String, dynamic>.from(rows.first as Map),
        final Map<dynamic, dynamic> value => Map<String, dynamic>.from(value),
        _ => null,
      };
      if (row == null) {
        return const _ServerPremiumEntitlement(isAvailable: true);
      }

      return _ServerPremiumEntitlement(
        isAvailable: true,
        isActive: row['is_active'] == true,
        source: PremiumEntitlementSource.fromServer(row['source']?.toString()),
        expiresAt: DateTime.tryParse(row['expires_at']?.toString() ?? ''),
      );
    } catch (e) {
      debugPrint('[SubscriptionCubit] Server entitlement error: $e');
      return const _ServerPremiumEntitlement();
    }
  }

  DateTime? _laterOf(DateTime? first, DateTime? second) {
    if (first == null) return second;
    if (second == null) return first;
    return first.isAfter(second) ? first : second;
  }

  PremiumEntitlementSource _effectiveSource({
    required bool active,
    required bool revenueCatActive,
    required PremiumEntitlementSource serverSource,
  }) {
    if (!active) return PremiumEntitlementSource.none;
    if (revenueCatActive && serverSource == PremiumEntitlementSource.referral) {
      return PremiumEntitlementSource.paidAndReferral;
    }
    if (revenueCatActive && serverSource == PremiumEntitlementSource.none) {
      return PremiumEntitlementSource.paid;
    }
    return serverSource;
  }

  @override
  Future<void> close() {
    clear();
    _pricingSub?.cancel();
    return super.close();
  }
}

class _ServerPremiumEntitlement {
  const _ServerPremiumEntitlement({
    this.isAvailable = false,
    this.isActive = false,
    this.source = PremiumEntitlementSource.none,
    this.expiresAt,
  });

  final bool isAvailable;
  final bool isActive;
  final PremiumEntitlementSource source;
  final DateTime? expiresAt;
}
