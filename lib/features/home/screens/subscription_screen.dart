// SILARAH — Subscription Screen (RevenueCat Dynamic Pricing)
//
//   "The price in local currency."
//
// Pricing is fetched exclusively from RevenueCat Offerings.
// No hardcoded fallback — shows error state if unavailable.
// Dynamic "Best value — save X%" on three-month card.
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:silarah/core/config/app_config.dart';
import 'package:silarah/features/pilot/pilot_copy.dart' show pilotEnabled;
import 'package:silarah/l10n/day_pass_copy.dart';
import 'package:silarah/l10n/browse_copy.dart';
import 'package:silarah/l10n/ui_copy.dart';
import 'dart:async';
import 'package:silarah/l10n/member_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../core/services/billing_portal_service.dart';
import '../../../core/services/subscription_service.dart';
import '../../../core/cubits/auth/auth_cubit.dart';
import '../../../core/cubits/auth/auth_state.dart';
import '../../../core/cubits/subscription/subscription_cubit.dart';
import '../../../core/cubits/subscription/subscription_state.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/loaders/silarah_shimmer.dart';
import 'legal_doc_screen.dart';
import '../../../core/router/home_tab.dart';
import '../../calls/calling_rules.dart';
import '../../calls/calls_hub.dart';

class SubscriptionScreen extends StatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  State<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends State<SubscriptionScreen>
    with SingleTickerProviderStateMixin {
  bool get _day => _selectedPlan == 'dayPass';
  // No recurring charge until the member explicitly chooses that plan.
  // Asynchronous refreshes may remove the pass but never substitute a plan.
  String? _choice;
  String get _selectedPlan {
    final selected = _choice ?? 'dayPass';
    if (selected == 'dayPass' && _pricing.dayPassPrice == null) return '';
    return selected;
  }

  late final AnimationController _headerAnim;
  late final Animation<double> _headerFade;
  late final Animation<Offset> _headerSlide;

  // Pricing (loaded from RevenueCat via SubscriptionService)
  DisplayPricing _pricing = DisplayPricing.loading();
  StreamSubscription<DisplayPricing>? _pricingSub;
  Timer? _countdownTimer;
  bool _purchaseFlowInProgress = false;

  @override
  void initState() {
    super.initState();
    _headerAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _headerFade = CurvedAnimation(parent: _headerAnim, curve: Curves.easeOut);
    _headerSlide = Tween<Offset>(
      begin: const Offset(0, 0.18),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _headerAnim, curve: Curves.easeOutCubic));
    _headerAnim.forward();
    _loadPricing();
    _countdownTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      final subscription = context.read<SubscriptionCubit>().state;
      final expiry = subscription.expiresAt;
      if (subscription.isTemporaryPromotional &&
          expiry != null &&
          !expiry.isAfter(DateTime.now())) {
        unawaited(
          context.read<SubscriptionCubit>().refreshEntitlement(),
        );
        return;
      }
      if (subscription.isTemporaryPromotional) setState(() {});
    });
  }

  Future<void> _loadPricing() async {
    // The hardware QA build has no billing SDK keys. Never fabricate a
    // purchasable price, even in debug. This preview has no purchase action.
    if (kDebugMode &&
        const bool.fromEnvironment('SILARAH_PREVIEW_DAY_PASS') &&
        pilotEnabled &&
        AppConfig.revenueCatAndroidKey.isEmpty &&
        AppConfig.revenueCatTestKey.isEmpty) {
      _pricing = const DisplayPricing(
          dayPassPrice: String.fromEnvironment('QA_PASS_PRICE'),
          monthlyPrice: String.fromEnvironment('QA_MONTH_PRICE'),
          threeMonthPrice: String.fromEnvironment('QA_QUARTER_PRICE'),
          savingsPercent: 16,
          source: PricingSource.preview);
      return;
    }
    // Get pricing from RevenueCat via SubscriptionService
    final service = SubscriptionService.instance;
    _pricingSub = service.pricingStream.listen((updated) {
      if (mounted) {
        setState(() => _pricing = updated);
      }
    });
    final pricing = service.currentPricing;

    if (pricing != null && mounted) {
      setState(() => _pricing = pricing);
    } else if (pricing == null) {
      // Nothing loaded yet (the store sign-in may have failed): ask now
      // instead of showing the loading card until the app is reopened.
      unawaited(service.retryPricing());
    }
  }

  Future<void> _retryPricing() async {
    setState(() => _pricing = DisplayPricing.loading());
    await SubscriptionService.instance.retryPricing();
  }

  @override
  void dispose() {
    _pricingSub?.cancel();
    _countdownTimer?.cancel();
    _headerAnim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final authState = context.watch<AuthCubit>().state;
    final gender =
        authState is AuthAuthenticated ? (authState.gender ?? 'male') : 'male';
    final isFemale = gender == 'female';

    final double screenHeight = MediaQuery.of(context).size.height;
    final bool isSmallScreen = screenHeight < 750;
    final preview = _pricing.source == PricingSource.preview;

    final double spaceLarge = isSmallScreen ? 16 : 20;
    final double spaceMedium = isSmallScreen ? 12 : 16;

    return BlocConsumer<SubscriptionCubit, SubscriptionState>(
      listener: (context, state) {
        if (state.successMessage != null) {
          _showSuccess(context, state.successMessage!);
          context.read<SubscriptionCubit>().clearMessages();
        }
        if (state.error != null) {
          _showError(context, state.error!);
          context.read<SubscriptionCubit>().clearMessages();
        }
      },
      builder: (context, state) {
        if (state.hasPaidPremium) {
          return _safeBackShell(
            context,
            Scaffold(
              backgroundColor: AppColors.obsidianNight,
              appBar: _appBar(),
              body: _PaidPremiumActiveView(
                isFemale: isFemale,
                dayPassUntil: state.isDayPass ? state.expiresAt : null,
                planSwitch: _PlanSwitchCard(
                  pricing: _pricing,
                  subscription: state,
                  isBusy: state.isLoading || _purchaseFlowInProgress,
                  onSwitch: _confirmPlanSwitch,
                ),
                onBackToProfile: _closeScreen,
              ),
            ),
          );
        }
        if (state.isReferralOnly) {
          return _safeBackShell(
            context,
            Scaffold(
              backgroundColor: AppColors.obsidianNight,
              appBar: _appBar(),
              body: _ReferralPremiumActiveView(
                expiresAt: state.expiresAt,
                isFemale: isFemale,
                onBackToProfile: _closeScreen,
              ),
            ),
          );
        }
        if (state.isTestOnly) {
          return _safeBackShell(
            context,
            Scaffold(
              backgroundColor: AppColors.obsidianNight,
              appBar: _appBar(),
              body: ComplimentaryPremiumView(
                expiresAt: state.expiresAt,
                isFemale: isFemale,
                onBackToProfile: _closeScreen,
              ),
            ),
          );
        }

        return _safeBackShell(
          context,
          Scaffold(
            backgroundColor: AppColors.obsidianNight,
            appBar: _appBar(),
            // The price and action stay in reach while the plans scroll.
            bottomNavigationBar: _pricing.isAvailable || preview
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.obsidianNight,
                      border: Border(
                        top: BorderSide(
                          color: AppColors.cardBorder,
                          width: AppDimensions.borderThin,
                        ),
                      ),
                    ),
                    child: SafeArea(
                      top: false,
                      minimum: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_selectedPlan.isEmpty)
                              UiText.verbatim(DayPassCopy.choose(context),
                                  textAlign: TextAlign.center,
                                  style: AppTypography.bodyMedium)
                            else if (preview)
                              UiText.verbatim(DayPassCopy.preview(context),
                                  style: AppTypography.bodyMedium)
                            else
                              _CtaButton(
                                selectedPlan: _selectedPlan,
                                pricing: _pricing,
                                isLoading:
                                    state.isLoading || _purchaseFlowInProgress,
                                isSmallScreen: isSmallScreen,
                                onTap: _startPurchase,
                              ),
                            const SizedBox(height: 6),
                            // Renewal terms belong beside the pay button,
                            // not only at the end of the page.
                            if (_selectedPlan.isNotEmpty)
                              UiText.verbatim(
                                _day
                                    ? DayPassCopy.once(context)
                                    : context.uiCopy(
                                        'Renews automatically at this price until you cancel in Google Play.',
                                      ),
                                textAlign: TextAlign.center,
                                style: AppTypography.caption.copyWith(
                                  fontSize: 12,
                                  height: 1.4,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                : null,
            body: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(20, 0, 20, isSmallScreen ? 20 : 40),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Header
                  SlideTransition(
                    position: _headerSlide,
                    child: FadeTransition(
                      opacity: _headerFade,
                      child: _Header(
                          isFemale: isFemale, isSmallScreen: isSmallScreen),
                    ),
                  ),

                  SizedBox(height: spaceLarge),

                  // Plan Cards
                  if (_pricing.source == PricingSource.loading)
                    _PricingStatusCard(
                      isLoading: true,
                      isSmallScreen: isSmallScreen,
                      onRetry: _retryPricing,
                    )
                  else if (!_pricing.isAvailable && !preview)
                    _PricingStatusCard(
                      isLoading: false,
                      isSmallScreen: isSmallScreen,
                      onRetry: _retryPricing,
                    )
                  else
                    PremiumPlanCards(
                      pricing: _pricing,
                      selectedPlan: _selectedPlan,
                      onSelect: (plan) => setState(() => _choice = plan),
                      isSmallScreen: isSmallScreen,
                    ),

                  SizedBox(height: spaceMedium),

                  // What's included
                  PremiumIncludedFeatures(
                      dayPass: _day,
                      isFemale: isFemale,
                      isSmallScreen: isSmallScreen),

                  SizedBox(height: spaceLarge),

                  // Secondary links
                  if (!preview)
                    _SecondaryLinks(
                      dayPass: _day,
                      isLoading: state.isLoading,
                      isSmallScreen: isSmallScreen,
                      onRestore: () =>
                          context.read<SubscriptionCubit>().restore(),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _appBar() => AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: context.uiCopy('Back'),
          onPressed: _closeScreen,
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: AppColors.pearlWhite,
            size: 20,
          ),
        ),
      );

  Widget _safeBackShell(BuildContext context, Widget child) {
    return PopScope(
      canPop: Navigator.of(context).canPop(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && context.mounted) context.go(HomeTab.profile.path);
      },
      child: child,
    );
  }

  void _closeScreen() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      context.go(HomeTab.profile.path);
    }
  }

  Future<void> _startPurchase() async {
    if (_purchaseFlowInProgress || _selectedPlan.isEmpty) return;
    final pricingReady =
        _pricing.isAvailable && (!_day || _pricing.dayPassPrice != null);
    if (!pricingReady) {
      _showError(context, 'Plans are not available right now.');
      return;
    }

    setState(() => _purchaseFlowInProgress = true);
    try {
      final entitlement = context.read<SubscriptionCubit>().state;
      if (entitlement.hasPaidPremium) {
        _closeScreen();
        return;
      }

      final planId = _day
          ? SubscriptionCubit.dayPassProductId
          : _selectedPlan == 'threeMonth'
              ? SubscriptionCubit.threeMonthProductId
              : SubscriptionCubit.monthlyProductId;
      await context.read<SubscriptionCubit>().purchase(planId);
    } finally {
      if (mounted) setState(() => _purchaseFlowInProgress = false);
    }
  }

  Future<void> _confirmPlanSwitch(SubscriptionPlan to) async {
    if (_purchaseFlowInProgress) return;
    final l10n = AppLocalizations.of(context);
    final subscription = context.read<SubscriptionCubit>().state;
    final note = _PlanSwitchCard.switchNote(
        context, l10n, _pricing, to, subscription.paidExpiresAt);
    if (note == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.obsidianNight,
        title: UiText.verbatim(
          l10n.subscription_switchConfirmTitle,
          style: AppTypography.bodyMedium.copyWith(fontWeight: FontWeight.w600),
        ),
        content: UiText.verbatim(note, style: AppTypography.body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: UiText.verbatim(l10n.common_button_cancel),
          ),
          TextButton(
            key: const ValueKey('plan-switch-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: UiText.verbatim(
              l10n.subscription_switchConfirmButton,
              style: AppTypography.buttonSecondary
                  .copyWith(color: AppColors.champagneGold),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _purchaseFlowInProgress = true);
    try {
      await context.read<SubscriptionCubit>().changePlan(to);
    } finally {
      if (mounted) setState(() => _purchaseFlowInProgress = false);
    }
  }

  void _showSuccess(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: UiText(
          message,
          style: AppTypography.body.copyWith(
            color: AppColors.readableOn(AppColors.verifiedTeal),
          ),
        ),
        backgroundColor: AppColors.verifiedTeal,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void _showError(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: UiText(
          message,
          style: AppTypography.body.copyWith(
            color: AppColors.readableOn(AppColors.softCoral),
          ),
        ),
        backgroundColor: AppColors.softCoral,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}

class _PaidPremiumActiveView extends StatelessWidget {
  const _PaidPremiumActiveView({
    required this.isFemale,
    required this.dayPassUntil,
    required this.planSwitch,
    required this.onBackToProfile,
  });

  final bool isFemale;
  final DateTime? dayPassUntil;
  final Widget planSwitch;
  final VoidCallback onBackToProfile;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(Icons.check_circle_outline_rounded,
                size: 20, color: AppColors.champagneGold),
            const SizedBox(width: 10),
            Expanded(
                child: UiText.verbatim(l10n.referral_premiumFeaturesUnlocked,
                    style: AppTypography.bodyMedium))
          ]),
          const SizedBox(height: 18),
          if (dayPassUntil != null) ...[
            DayPassSummary(until: dayPassUntil!),
            const SizedBox(height: 16),
          ],
          PremiumIncludedFeatures(
              isFemale: isFemale, inline: true, dayPass: dayPassUntil != null),
          const SizedBox(height: 16),
          if (dayPassUntil == null) planSwitch,
          if (dayPassUntil == null)
            SizedBox(
              height: AppDimensions.buttonHeight,
              // The filled-button text style is background-coloured on light
              // themes, so an outlined button needs the accent style.
              child: OutlinedButton.icon(
                onPressed: () => _SecondaryLinks._openBillingPortal(context),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.champagneGold,
                  side: BorderSide(color: AppColors.goldBorder),
                ),
                icon: Icon(Icons.settings_outlined,
                    color: AppColors.champagneGold),
                label: UiText(
                  context.uiCopy('Manage Subscription'),
                  style: AppTypography.buttonSecondary,
                ),
              ),
            ),
          const SizedBox(height: AppDimensions.space12),
          SizedBox(
            height: AppDimensions.buttonHeight,
            child: ElevatedButton.icon(
              onPressed: onBackToProfile,
              icon: const Icon(Icons.person_outline_rounded),
              label: UiText(
                l10n.referral_premiumBackToProfile,
                style: AppTypography.button,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The plan in force and a switch to the other one. Monthly to 3 months is
/// charged now with the unused monthly days added on; 3 months to monthly
/// waits for the next renewal (see [PlanSwitch]).
class _PlanSwitchCard extends StatelessWidget {
  const _PlanSwitchCard({
    required this.pricing,
    required this.subscription,
    required this.isBusy,
    required this.onSwitch,
  });

  final DisplayPricing pricing;
  final SubscriptionState subscription;
  final bool isBusy;
  final ValueChanged<SubscriptionPlan> onSwitch;

  static String _date(BuildContext context, DateTime date) =>
      MaterialLocalizations.of(context).formatMediumDate(date.toLocal());

  /// What the switch to [to] costs and when it starts, or null when that
  /// cannot be stated truthfully (no prices, or no renewal date).
  static String? switchNote(
    BuildContext context,
    AppLocalizations l10n,
    DisplayPricing pricing,
    SubscriptionPlan to,
    DateTime? renewsAt,
  ) {
    if (!pricing.isAvailable) return null;
    if (to == SubscriptionPlan.threeMonth) {
      return l10n.subscription_switchUpgradeNote(pricing.threeMonthPrice);
    }
    if (renewsAt == null) return null;
    return l10n.subscription_switchDowngradeNote(
        _date(context, renewsAt), pricing.monthlyPrice);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final current = subscription.paidPlan;
    if (current == null ||
        current == SubscriptionPlan.dayPass ||
        !pricing.isAvailable) {
      return const SizedBox.shrink();
    }
    final to = PlanSwitch.otherPlan(current);
    final startsAt = subscription.scheduledPlan == to
        ? subscription.scheduledPlanStartsAt
        : null;
    // A failed renewal is fixed in Google Play first.
    final note = subscription.status == SubscriptionStatus.grace
        ? null
        : switchNote(context, l10n, pricing, to, subscription.paidExpiresAt);

    final currentLabel = current == SubscriptionPlan.monthly
        ? l10n.subscription_planMonthlyCurrent(pricing.monthlyPrice)
        : l10n.subscription_planThreeMonthCurrent(pricing.threeMonthPrice);
    final switchLabel = to == SubscriptionPlan.threeMonth
        ? l10n.subscription_switchToThreeMonth(pricing.threeMonthPrice)
        : l10n.subscription_switchToMonthly(pricing.monthlyPrice);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimensions.space12),
      child: Container(
        padding: const EdgeInsets.all(AppDimensions.space16),
        decoration: BoxDecoration(
          color: AppColors.champagneGold.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
          border: Border.all(color: AppColors.goldBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            UiText.verbatim(currentLabel,
                style: AppTypography.bodyMedium
                    .copyWith(fontWeight: FontWeight.w600)),
            if (startsAt != null) ...[
              const SizedBox(height: AppDimensions.space8),
              UiText.verbatim(
                l10n.subscription_switchScheduled(
                    pricing.monthlyPrice, _date(context, startsAt)),
                style: AppTypography.bodyMedium
                    .copyWith(color: AppColors.verifiedTeal),
              ),
            ] else if (note != null) ...[
              const SizedBox(height: AppDimensions.space8),
              UiText.verbatim(note, style: AppTypography.caption),
              const SizedBox(height: AppDimensions.space12),
              ConstrainedBox(
                constraints:
                    const BoxConstraints(minHeight: AppDimensions.buttonHeight),
                child: OutlinedButton.icon(
                  key: const ValueKey('plan-switch-button'),
                  onPressed: isBusy ? null : () => onSwitch(to),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.champagneGold,
                    side: BorderSide(color: AppColors.goldBorder),
                  ),
                  icon: isBusy
                      ? SilarahActivityIndicator(
                          size: 18,
                          color: AppColors.champagneGold,
                        )
                      : Icon(Icons.swap_horiz_rounded,
                          color: AppColors.champagneGold),
                  label: UiText.verbatim(
                    switchLabel,
                    style: AppTypography.buttonSecondary,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The account status and benefits use the same surfaces as Profile.
class ComplimentaryPremiumView extends StatelessWidget {
  const ComplimentaryPremiumView(
      {super.key,
      required this.expiresAt,
      required this.isFemale,
      required this.onBackToProfile});
  final DateTime? expiresAt;
  final bool isFemale;
  final VoidCallback onBackToProfile;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final local = MaterialLocalizations.of(context);
    final expiry = expiresAt?.toLocal();
    final date = expiry == null ? null : local.formatMediumDate(expiry);
    final time = expiry == null
        ? null
        : local.formatTimeOfDay(TimeOfDay.fromDateTime(expiry),
            alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
          child: Center(
              child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DecoratedBox(
                    key: const ValueKey('gift-summary'),
                    decoration: BoxDecoration(
                        color: AppColors.surfaceGlass,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.cardBorder)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12),
                      child: Row(children: [
                        Icon(Icons.card_giftcard_rounded,
                            size: 21, color: AppColors.champagneGold),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              UiText.verbatim(MemberCopy.complimentary(context),
                                  style: AppTypography.bodyMedium.copyWith(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.pearlWhite)),
                              if (expiry != null) ...[
                                const SizedBox(height: 3),
                                UiText.verbatim(
                                    strings.referral_premiumEndsAt(
                                        '$date · $time'),
                                    style: AppTypography.caption
                                        .copyWith(fontSize: 13)),
                              ],
                            ]))
                      ]),
                    ),
                  ),
                  Padding(
                      padding:
                          const EdgeInsetsDirectional.fromSTEB(2, 10, 2, 16),
                      child: UiText.verbatim(MemberCopy.noCharge(context),
                          style: AppTypography.bodyMuted
                              .copyWith(fontSize: 13, height: 1.45))),
                  PremiumIncludedFeatures(isFemale: isFemale, inline: true),
                  const SizedBox(height: 10),
                  UiText.verbatim(MemberCopy.paidLater(context),
                      style: AppTypography.caption.copyWith(height: 1.45)),
                  const SizedBox(height: 10),
                  TextButton(
                      onPressed: onBackToProfile,
                      style:
                          TextButton.styleFrom(minimumSize: const Size(0, 48)),
                      child: UiText.verbatim(
                          strings.referral_premiumBackToProfile,
                          style: AppTypography.bodyMedium
                              .copyWith(color: AppColors.champagneGold),
                          textAlign: TextAlign.center)),
                ]),
          )),
        ));
  }
}

class _ReferralPremiumActiveView extends StatelessWidget {
  const _ReferralPremiumActiveView({
    required this.expiresAt,
    required this.isFemale,
    required this.onBackToProfile,
  });

  final DateTime? expiresAt;
  final bool isFemale;
  final VoidCallback onBackToProfile;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final expiry = expiresAt?.toLocal();
    final remaining = expiry?.difference(DateTime.now());
    final remainingLabel = _remainingLabel(l10n, remaining);
    final expiryLabel = expiry == null
        ? null
        : '${MaterialLocalizations.of(context).formatMediumDate(expiry)} · '
            '${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(expiry))}';

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(Icons.card_giftcard_rounded,
                size: 20, color: AppColors.champagneGold),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  UiText.verbatim(l10n.referral_premiumActiveTitle,
                      style: AppTypography.bodyMedium),
                  if (expiryLabel != null)
                    UiText.verbatim(l10n.referral_premiumEndsAt(expiryLabel),
                        style: AppTypography.caption),
                  if (remaining != null)
                    UiText.verbatim(remainingLabel,
                        style: AppTypography.captionMedium),
                ])),
          ]),
          const SizedBox(height: 12),
          UiText.verbatim(l10n.referral_premiumNoPayment,
              style: AppTypography.bodyMuted),
          const SizedBox(height: 16),
          PremiumIncludedFeatures(isFemale: isFemale, inline: true),
          const SizedBox(height: 12),
          UiText.verbatim(l10n.referral_premiumPlansAfter,
              style: AppTypography.caption),
          const SizedBox(height: 10),
          TextButton(
              onPressed: onBackToProfile,
              child: UiText.verbatim(l10n.referral_premiumBackToProfile,
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.champagneGold))),
        ],
      ),
    );
  }

  static String _remainingLabel(
    AppLocalizations l10n,
    Duration? remaining,
  ) {
    if (remaining == null) return l10n.referral_premiumRemainingDaysHours(3, 0);
    if (remaining <= Duration.zero) return l10n.referral_premiumEndingNow;
    final days = remaining.inDays;
    final hours = remaining.inHours.remainder(24);
    final minutes = remaining.inMinutes.remainder(60);
    if (days > 0) {
      return l10n.referral_premiumRemainingDaysHours(days, hours);
    }
    if (hours > 0) {
      return l10n.referral_premiumRemainingHoursMinutes(hours, minutes);
    }
    return l10n.referral_premiumRemainingMinutes(
      remaining.inMinutes.clamp(1, 59),
    );
  }
}

// Header
class _Header extends StatelessWidget {
  const _Header({this.isFemale = false, this.isSmallScreen = false});
  final bool isFemale;
  final bool isSmallScreen;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.workspace_premium_rounded,
                color: AppColors.champagneGold, size: 26),
            const SizedBox(width: 10),
            Expanded(
              child: UiText(
                isFemale ? 'Unlock Premium' : 'Unlock Silarah',
                style: AppTypography.screenTitle.copyWith(
                  fontSize: isSmallScreen ? 22 : 26,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        UiText(
          isFemale
              ? 'You already message free.\nUnlock advanced features.'
              : 'Women message free.\nMen subscribe to connect.',
          style: AppTypography.bodyMuted.copyWith(
            height: 1.4,
            fontSize: 14,
          ),
        ),
      ],
    );
  }
}

// Plan Cards
class _PricingStatusCard extends StatelessWidget {
  const _PricingStatusCard({
    required this.isLoading,
    required this.isSmallScreen,
    required this.onRetry,
  });

  final bool isLoading;
  final bool isSmallScreen;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: context.uiCopy(
          isLoading ? 'Loading subscription plans' : 'Plans unavailable'),
      child: Container(
        padding: EdgeInsets.all(isSmallScreen ? 16 : 20),
        decoration: BoxDecoration(
          color: AppColors.surfaceGlass,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Row(
          children: [
            SizedBox.square(
              dimension: isSmallScreen ? 36 : 42,
              child: isLoading
                  ? SilarahPulseLoader(
                      size: 30,
                      accentColor: AppColors.champagneGold,
                      highlightColor: AppColors.champagneLight,
                      markColor: AppColors.obsidianNight,
                      coreGradientColors: [
                        AppColors.champagneGold,
                        AppColors.champagneLight,
                      ],
                    )
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.goldGlow,
                      ),
                      child: Icon(
                        Icons.cloud_off_rounded,
                        color: AppColors.champagneGold,
                        size: 20,
                      ),
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  UiText(
                    isLoading ? 'Loading plans' : 'Plans couldn’t load',
                    style: AppTypography.body.copyWith(
                      color: AppColors.pearlWhite,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (isLoading) ...[
                    const SizedBox(height: 3),
                    UiText('Getting secure pricing from the store…',
                        style: AppTypography.caption.copyWith(height: 1.4)),
                  ],
                ],
              ),
            ),
            if (!isLoading)
              IconButton(
                tooltip: context.uiCopy('Try again'),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
              ),
          ],
        ),
      ),
    );
  }
}

class PremiumPlanCards extends StatelessWidget {
  final DisplayPricing pricing;
  final String selectedPlan;
  final void Function(String) onSelect;
  final bool isSmallScreen;

  const PremiumPlanCards({
    super.key,
    required this.pricing,
    required this.selectedPlan,
    required this.onSelect,
    this.isSmallScreen = false,
  });

  @override
  Widget build(BuildContext context) {
    final monthly = _PlanCard(
      planId: 'monthly',
      label: 'Monthly',
      price: pricing.monthlyPrice,
      period: 'per month',
      billing: 'Billed monthly',
      savings: null,
      isSelected: selectedPlan == 'monthly',
      isSmallScreen: isSmallScreen,
      onTap: () => onSelect('monthly'),
    );
    final quarterly = _PlanCard(
      planId: 'threeMonth',
      label: '3 Months',
      price: pricing.threeMonthPrice,
      period: 'for 3 months',
      billing: 'Billed every 3 months',
      savings: pricing.savingsPercent,
      isSelected: selectedPlan == 'threeMonth',
      isSmallScreen: isSmallScreen,
      onTap: () => onSelect('threeMonth'),
    );
    final recurring = LayoutBuilder(builder: (context, bounds) {
      if (bounds.maxWidth < 320 ||
          MediaQuery.textScalerOf(context).scale(14) > 18) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [monthly, const SizedBox(height: 10), quarterly],
        );
      }
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: monthly),
            const SizedBox(width: 12),
            Expanded(child: quarterly),
          ],
        ),
      );
    });
    final price = pricing.dayPassPrice;
    if (price == null) return recurring;
    final selected = selectedPlan == 'dayPass';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Semantics(
        key: const ValueKey('premium-plan-dayPass'),
        button: true,
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: GestureDetector(
          onTap: () => onSelect('dayPass'),
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.all(isSmallScreen ? 12 : 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: selected ? AppColors.goldGlow : AppColors.surfaceGlass,
              border: Border.all(
                  color:
                      selected ? AppColors.champagneGold : AppColors.cardBorder,
                  width: selected ? 1.5 : 1),
            ),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Icon(
                        selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        size: 18,
                        color: selected
                            ? AppColors.champagneGold
                            : AppColors.slateMist),
                    const SizedBox(width: 8),
                    Expanded(
                        child: UiText.verbatim(DayPassCopy.title(context),
                            style: AppTypography.bodyMedium)),
                    const SizedBox(width: 8),
                    UiText.verbatim(price,
                        style: AppTypography.bodyMedium.copyWith(
                            color: AppColors.champagneGold,
                            fontWeight: FontWeight.w700)),
                  ]),
                  const SizedBox(height: 5),
                  UiText.verbatim(
                      '${DayPassCopy.once(context)} ${DayPassCopy.calls(context)}',
                      style: AppTypography.caption.copyWith(height: 1.4)),
                  if (selected) ...[
                    const SizedBox(height: 4),
                    UiText.verbatim(DayPassCopy.balance(context),
                        style: AppTypography.caption.copyWith(height: 1.4)),
                  ],
                ]),
          ),
        ),
      ),
      const SizedBox(height: 10),
      recurring,
    ]);
  }
}

class DayPassSummary extends StatelessWidget {
  const DayPassSummary({super.key, required this.until});
  final DateTime until;

  @override
  Widget build(BuildContext context) {
    final local = until.toLocal();
    final material = MaterialLocalizations.of(context);
    final date = material.formatMediumDate(local);
    final time = material.formatTimeOfDay(TimeOfDay.fromDateTime(local),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      UiText.verbatim(DayPassCopy.title(context),
          style: AppTypography.bodyMedium),
      const SizedBox(height: 4),
      UiText.verbatim('${DayPassCopy.ends(context)} $date · $time',
          style: AppTypography.bodyMedium
              .copyWith(color: AppColors.champagneGold)),
      const SizedBox(height: 6),
      UiText.verbatim(
          '${DayPassCopy.once(context)} ${DayPassCopy.calls(context)} ${DayPassCopy.balance(context)}',
          style: AppTypography.caption.copyWith(height: 1.45)),
    ]);
  }
}

class _PlanCard extends StatelessWidget {
  final String planId;
  final String label;
  final String price;
  final String period;
  final String billing;
  final int? savings;
  final bool isSelected;
  final bool isSmallScreen;
  final VoidCallback onTap;

  const _PlanCard({
    required this.planId,
    required this.label,
    required this.price,
    required this.period,
    required this.billing,
    required this.savings,
    required this.isSelected,
    required this.onTap,
    this.isSmallScreen = false,
  });

  @override
  Widget build(BuildContext context) {
    final borderColor =
        isSelected ? AppColors.champagneGold : AppColors.cardBorder;

    return Semantics(
        key: ValueKey('premium-plan-$planId'),
        button: true,
        selected: isSelected,
        inMutuallyExclusiveGroup: true,
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: isSelected ? AppColors.goldGlow : AppColors.surfaceGlass,
              border:
                  Border.all(color: borderColor, width: isSelected ? 1.5 : 1),
            ),
            padding: EdgeInsets.all(isSmallScreen ? 12 : 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                    child: UiText(label,
                        style: AppTypography.bodyMedium.copyWith(fontSize: 14)),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                      isSelected
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 20,
                      color: isSelected
                          ? AppColors.champagneGold
                          : AppColors.slateMist),
                ]),
                const SizedBox(height: 6),
                UiText.verbatim(price,
                    style: AppTypography.screenTitle.copyWith(
                      fontSize: isSmallScreen ? 21 : 24,
                      color: isSelected
                          ? AppColors.champagneGold
                          : AppColors.pearlWhite,
                    )),
                const SizedBox(height: 2),
                UiText(period,
                    style: AppTypography.captionMedium.copyWith(fontSize: 13)),
                const SizedBox(height: 4),
                UiText(billing,
                    style: AppTypography.caption
                        .copyWith(fontSize: 12, height: 1.35)),
                if (savings != null && savings! > 0) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      color: AppColors.champagneGold,
                    ),
                    child: UiText.verbatim(
                      context
                          .uiCopyWith('SAVE {percent}%', {'percent': savings!}),
                      style: AppTypography.sectionLabel.copyWith(
                        color: AppColors.readableOn(AppColors.champagneGold),
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ));
  }
}

// Included Features
class PremiumIncludedFeatures extends StatelessWidget {
  const PremiumIncludedFeatures(
      {super.key,
      this.isFemale = false,
      this.isSmallScreen = false,
      this.dayPass = false,
      this.inline = false});
  final bool dayPass;
  final bool inline;
  final bool isFemale;
  final bool isSmallScreen;

  static const _maleFeatures = [
    (Icons.favorite_rounded, '25 interests per day'),
    (Icons.chat_bubble_outline_rounded, 'Full messaging access'),
    (Icons.visibility_rounded, 'See everyone who viewed your profile'),
    (Icons.hub_outlined, 'Mutual compatibility insights'),
    (Icons.bookmarks_outlined, 'Private shortlists, notes & reminders'),
    (Icons.visibility_off_outlined, 'Incognito discovery'),
    (Icons.rocket_launch_outlined, 'One profile boost per week'),
  ];

  static const _femaleFeatures = [
    (Icons.favorite_rounded, '25 interests per day'),
    (Icons.hub_outlined, 'Mutual compatibility insights'),
    (Icons.bookmarks_outlined, 'Private shortlists, notes & reminders'),
    (Icons.visibility_off_outlined, 'Incognito discovery'),
    (Icons.rocket_launch_outlined, 'Weekly profile boost'),
    (Icons.visibility_rounded, 'See everyone who viewed your profile'),
  ];

  /// Voice calls are listed only while calling is switched on (spec 12.6):
  /// advertising a feature that is not live would mislead buyers. Minutes
  /// come from the server.
  List<(IconData, String)> _features(
      BuildContext context, CallingRules? rules) {
    final base = isFemale ? _femaleFeatures : _maleFeatures;
    if (dayPass || rules == null || !rules.hasAllowance) return base;
    final allowance =
        context.uiCopyWith(CallingRules.allowanceCopy, rules.copyValues);
    final calls = (
      Icons.call_outlined,
      isFemale
          ? "$allowance ${context.uiCopy('Women answer calls free, without Premium.')}"
          : allowance,
    );
    // Keep the expiry and reset period visible near the plan prices.
    return [calls, ...base];
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CallingRules?>(
      valueListenable: CallsHub.instance.rules,
      builder: (context, rules, _) => _list(context, _features(context, rules)),
    );
  }

  Widget _list(BuildContext context, List<(IconData, String)> features) {
    if (inline) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        UiText(context.uiCopy("WHAT'S INCLUDED"),
            style: AppTypography.sectionLabel.copyWith(fontSize: 11)),
        const SizedBox(height: 5),
        for (final feature in features)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(children: [
              Icon(feature.$1, color: AppColors.champagneGold, size: 17),
              const SizedBox(width: 12),
              Expanded(
                  child: UiText.verbatim(context.uiCopy(feature.$2),
                      style: AppTypography.body
                          .copyWith(fontSize: 14, height: 1.35))),
            ]),
          ),
        Divider(height: 22, color: AppColors.cardBorder),
        UiText.verbatim(BrowseText.free(context),
            style: AppTypography.captionMedium),
      ]);
    }
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: AppColors.surfaceGlass,
        border: Border.all(color: AppColors.cardBorder),
      ),
      padding: EdgeInsets.all(isSmallScreen ? 12 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          UiText(
            context.uiCopy("WHAT'S INCLUDED"),
            style: AppTypography.sectionLabel.copyWith(
              fontSize: isSmallScreen ? 10 : 12,
            ),
          ),
          SizedBox(height: isSmallScreen ? 10 : 16),
          ...features.map((f) => _FeatureRow(
              icon: f.$1, label: f.$2, isSmallScreen: isSmallScreen)),
          const Divider(),
          UiText.verbatim(BrowseText.free(context),
              style: AppTypography.bodyMuted),
        ],
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isSmallScreen;

  const _FeatureRow(
      {required this.icon, required this.label, this.isSmallScreen = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: isSmallScreen ? 8 : 12),
      child: Row(
        children: [
          Container(
            width: isSmallScreen ? 24 : 32,
            height: isSmallScreen ? 24 : 32,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.goldGlow,
            ),
            child: Icon(icon,
                color: AppColors.champagneGold, size: isSmallScreen ? 12 : 16),
          ),
          SizedBox(width: isSmallScreen ? 8 : 12),
          Expanded(
            child: UiText(context.uiCopy(label),
                style: AppTypography.body
                    .copyWith(fontSize: isSmallScreen ? 12 : 14)),
          ),
        ],
      ),
    );
  }
}

// CTA Button
class _CtaButton extends StatelessWidget {
  final String selectedPlan;
  final DisplayPricing pricing;
  final bool isLoading;
  final bool isSmallScreen;
  final VoidCallback onTap;

  const _CtaButton({
    required this.selectedPlan,
    required this.pricing,
    required this.isLoading,
    required this.onTap,
    this.isSmallScreen = false,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final label = selectedPlan == 'dayPass'
        ? '${DayPassCopy.buy(context)} · ${pricing.dayPassPrice}'
        : selectedPlan == 'threeMonth'
            ? l10n.subscription_button_three_month(pricing.threeMonthPrice)
            : l10n.subscription_button_monthly(pricing.monthlyPrice);

    return Semantics(
        button: true,
        enabled: !isLoading,
        child: GestureDetector(
          onTap: isLoading ? null : onTap,
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 150),
            constraints: BoxConstraints(minHeight: isSmallScreen ? 48 : 56),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: isLoading
                  ? AppColors.champagneGold.withValues(alpha: 0.5)
                  : AppColors.champagneGold,
            ),
            alignment: Alignment.center,
            child: isLoading
                ? SilarahPulseLoader(
                    size: 26,
                    accentColor: AppColors.obsidianNight,
                    highlightColor: AppColors.obsidianDeep,
                    markColor: AppColors.champagneLight,
                    coreGradientColors: [
                      AppColors.obsidianNight,
                      AppColors.obsidianDeep,
                    ],
                  )
                : UiText.verbatim(label,
                    textAlign: TextAlign.center,
                    style: AppTypography.button
                        .copyWith(fontSize: isSmallScreen ? 14 : 16)),
          ),
        ));
  }
}

// Secondary Links
class _SecondaryLinks extends StatelessWidget {
  final bool isLoading;
  final bool isSmallScreen;
  final VoidCallback onRestore;
  final bool dayPass;

  const _SecondaryLinks({
    required this.isLoading,
    required this.onRestore,
    required this.dayPass,
    this.isSmallScreen = false,
  });

  @override
  Widget build(BuildContext context) {
    final actionStyle = AppTypography.caption.copyWith(
      color: AppColors.champagneGold,
      fontSize: isSmallScreen ? 12 : 13,
    );
    final actionButtonStyle = TextButton.styleFrom(
      padding: EdgeInsets.symmetric(
        horizontal: 8,
        vertical: isSmallScreen ? 4 : 8,
      ),
      minimumSize: const Size(48, 48),
    );
    return Column(
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              onPressed: isLoading ? null : onRestore,
              style: actionButtonStyle,
              child: UiText(
                context.uiCopy('Restore Purchase'),
                style: actionStyle,
              ),
            ),
            UiText('·',
                style:
                    AppTypography.caption.copyWith(color: AppColors.slateMist)),
            TextButton(
              onPressed: () => _openBillingPortal(context),
              style: actionButtonStyle,
              child: UiText(
                context.uiCopy('Manage Subscription'),
                style: actionStyle,
              ),
            ),
          ],
        ),
        SizedBox(height: isSmallScreen ? 2 : 4),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 2,
          runSpacing: 0,
          children: [
            TextButton(
              onPressed: () => _openLegalPage(context, 'privacy'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: UiText(context.uiCopy('Privacy Policy'),
                  style: AppTypography.caption
                      .copyWith(fontSize: isSmallScreen ? 11 : 12)),
            ),
            UiText('·',
                style:
                    AppTypography.caption.copyWith(color: AppColors.slateMist)),
            TextButton(
              onPressed: () => _openLegalPage(context, 'tos'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: UiText(context.uiCopy('Terms of Service'),
                  style: AppTypography.caption
                      .copyWith(fontSize: isSmallScreen ? 11 : 12)),
            ),
            UiText('·',
                style:
                    AppTypography.caption.copyWith(color: AppColors.slateMist)),
            TextButton(
              onPressed: () => _openLegalPage(context, 'refund-policy'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: UiText(context.uiCopy('Refund Policy'),
                  style: AppTypography.caption
                      .copyWith(fontSize: isSmallScreen ? 11 : 12)),
            ),
          ],
        ),
        SizedBox(height: isSmallScreen ? 4 : 8),
        if (!dayPass)
          UiText(
            context.uiCopy(
              'Auto-renews at the displayed price and billing period unless cancelled in Google Play before the renewal date shown there.\nCancellation normally keeps access through the paid period and does not automatically refund it. Statutory rights apply.',
            ),
            style: AppTypography.caption.copyWith(fontSize: 12, height: 1.5),
            textAlign: TextAlign.center,
          ),
      ],
    );
  }

  static void _openLegalPage(BuildContext context, String type) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => LegalDocScreen(type: type)),
    );
  }

  static Future<void> _openBillingPortal(BuildContext context) async {
    final opened = await BillingPortalService.openGooglePlaySubscriptions();
    if (opened || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: UiText(
          context.uiCopy(
            'Unable to open Google Play subscriptions. Try again.',
          ),
        ),
      ),
    );
  }
}

// Free For Women Screen
// _FreeForWomenScreen removed — women now see the main subscription
// screen with differentiated messaging (isFemale: true).
