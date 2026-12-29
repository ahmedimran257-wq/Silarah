// SILARAH — Interests Inbox (Items 17, 18, 19, 21, 22, 26)
//
// Items implemented here:
//   17 — Daily limit counter banner in Sent tab header (male only)
//   18 — Expiry countdown on pending received cards
//   19 — Withdraw confirm dialog on Sent tab
//   21 — Match modal: remove 48h note, show "Bismillah" CTA
//   22 — All cooling period text removed
//   26 — SilarahEmptyState on both tabs
import '../../../core/models/interest_note.dart';
import 'package:silarah/l10n/ui_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../core/cubits/interests/interests_cubit.dart';
import '../../../core/cubits/interests/interests_state.dart';
import '../../../core/models/discovery_profile.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/silarah_empty_state.dart';
import '../../../core/widgets/buttons/silarah_pressable.dart';
import '../../../core/widgets/loaders/silarah_blur_image.dart';
import '../../../core/widgets/loaders/silarah_shimmer.dart';
import '../../../core/widgets/overlays/silarah_dialog.dart';
import '../../../l10n/generated/app_localizations.dart';
import 'chat_navigation.dart';

class InterestsScreen extends StatefulWidget {
  const InterestsScreen({super.key, this.onExplore});
  final VoidCallback? onExplore;

  @override
  State<InterestsScreen> createState() => _InterestsScreenState();
}

class _InterestsScreenState extends State<InterestsScreen>
    with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  late final TabController _tabCtrl;
  bool _openingProfile = false;

  Future<void> _openProfile(InterestEntry entry) async {
    if (_openingProfile ||
        ModalRoute.of(context)?.isCurrent != true ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    _openingProfile = true;
    try {
      await context.push('/profile/${entry.profile.id}');
    } finally {
      _openingProfile = false;
    }
  }

  final Set<String> _acceptingInterestIds = <String>{};
  final Set<String> _processingInterestIds = <String>{};

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  void _showMutualMatchModal(DiscoveryProfile profile) {
    HapticFeedback.mediumImpact();
    showSilarahDialog<void>(
      context: context,
      barrierColor: AppColors.obsidianNight.withValues(alpha: 0.85),
      builder: (context) => Center(
        child: Padding(
          padding:
              const EdgeInsets.symmetric(horizontal: AppDimensions.space24),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(AppDimensions.radiusCard),
            child: SingleChildScrollView(
                child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.cardBorder)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.forum_outlined,
                      size: 24, color: AppColors.champagneGold),
                  const SizedBox(height: 12),
                  UiText(
                    context.uiCopy('You have a mutual interest.'),
                    textAlign: TextAlign.center,
                    style: AppTypography.screenTitle
                        .copyWith(color: AppColors.pearlWhite, fontSize: 18),
                  ),
                  const SizedBox(height: AppDimensions.space12),

                  UiText(
                    context.uiCopy('Say bismillah and begin a conversation.'),
                    style: AppTypography.bodyMuted.copyWith(height: 1.6),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: AppDimensions.space16),

                  // Message Now CTA — gold, full width
                  SizedBox(
                    width: double.infinity,
                    height: AppDimensions.buttonHeight,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.champagneGold,
                        foregroundColor:
                            AppColors.readableOn(AppColors.champagneGold),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimensions.radiusButton),
                        ),
                        elevation: 0,
                      ),
                      onPressed: () async {
                        HapticFeedback.mediumImpact();
                        Navigator.of(context).pop();
                        await openChatForProfile(this.context, profile);
                      },
                      child: UiText(context.uiCopy('Message Now'),
                          style: AppTypography.button),
                    ),
                  ),
                  const SizedBox(height: AppDimensions.space12),

                  // Maybe later
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: UiText(
                      context.uiCopy('Maybe later'),
                      style: AppTypography.caption
                          .copyWith(color: AppColors.slateMist),
                    ),
                  ),
                ],
              ),
            )),
          ),
        ),
      ),
    );
  }

  /// Accept and Decline on the same card share one guard, so a quick
  /// Accept-then-Decline never sends both and reports a false failure.
  bool _isResponding(String interestId) =>
      _acceptingInterestIds.contains(interestId) ||
      _processingInterestIds.contains(interestId);

  Future<void> _acceptInterest(InterestEntry entry) async {
    if (_isResponding(entry.id)) return;
    setState(() => _acceptingInterestIds.add(entry.id));
    final accepted =
        await context.read<InterestsCubit>().acceptInterest(entry.id);
    if (!mounted) return;
    setState(() => _acceptingInterestIds.remove(entry.id));
    if (!accepted) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          content: UiText(context
              .uiCopy('The interest could not be accepted. Please retry.')),
        ));
      return;
    }
    _showMutualMatchModal(entry.profile);
  }

  Future<void> _declineInterest(InterestEntry entry) async {
    if (_isResponding(entry.id)) return;
    setState(() => _processingInterestIds.add(entry.id));
    final declined =
        await context.read<InterestsCubit>().declineInterest(entry.id);
    if (!mounted) return;
    setState(() => _processingInterestIds.remove(entry.id));
    if (!declined) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: UiText(context.uiCopy(
          'The interest could not be declined. Please retry.',
        )),
      ));
    }
  }

  void _showWithdrawDialog(InterestEntry entry) {
    if (_processingInterestIds.contains(entry.id)) return;
    HapticFeedback.selectionClick();
    showSilarahDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimensions.radiusCard),
          side: BorderSide(color: AppColors.cardBorder),
        ),
        title: UiText(context.uiCopy('Withdraw interest?'),
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.pearlWhite, fontSize: 17)),
        content: UiText(
          context.uiCopy("They won't be notified."),
          style: AppTypography.bodyMuted,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: UiText(context.uiCopy('Cancel'),
                style:
                    AppTypography.caption.copyWith(color: AppColors.slateMist)),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              setState(() => _processingInterestIds.add(entry.id));
              final withdrawn = await context
                  .read<InterestsCubit>()
                  .withdrawInterest(entry.id);
              if (!mounted) return;
              setState(() => _processingInterestIds.remove(entry.id));
              if (!withdrawn) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: UiText(context.uiCopy(
                    'The interest could not be withdrawn. Please retry.',
                  )),
                ));
              }
            },
            child: UiText(context.uiCopy('Withdraw'),
                style: AppTypography.bodyMedium
                    .copyWith(color: AppColors.softCoral, fontSize: 14)),
          ),
        ],
      ),
    );
  }

  // Build
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return BlocBuilder<InterestsCubit, InterestsState>(
      builder: (context, state) {
        return Column(
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppDimensions.space24,
                AppDimensions.space16,
                AppDimensions.space24,
                0,
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: UiText(AppLocalizations.of(context).interests_title,
                    style: AppTypography.screenTitle),
              ),
            ),
            const SizedBox(height: AppDimensions.space16),

            // Tab bar
            Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: AppDimensions.space24),
              // An inset track with a raised thumb that slides between tabs.
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: AppColors.champagneGold.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: TabBar(
                  controller: _tabCtrl,
                  labelPadding: const EdgeInsets.symmetric(
                      horizontal: AppDimensions.space6),
                  labelStyle: AppTypography.bodyMedium
                      .copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                  unselectedLabelStyle:
                      AppTypography.bodyMuted.copyWith(fontSize: 14),
                  labelColor: AppColors.champagneGold,
                  unselectedLabelColor: AppColors.slateMist,
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicator: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.07),
                        blurRadius: 10,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  splashBorderRadius: BorderRadius.circular(999),
                  dividerColor: Colors.transparent,
                  tabs: [
                    Tab(
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              UiText(AppLocalizations.of(context)
                                  .interests_tab_received),
                              if (state.pendingReceived.isNotEmpty) ...[
                                const SizedBox(width: AppDimensions.space6),
                                _CountBadge(
                                    count: state.pendingReceived.length),
                              ],
                            ],
                          )),
                    ),
                    Tab(
                        child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: UiText(AppLocalizations.of(context)
                                .interests_tab_sent))),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppDimensions.space16),

            // Tab content
            Expanded(
              child: TabBarView(
                controller: _tabCtrl,
                children: [
                  // Received tab
                  state.displayReceived.isEmpty
                      ? SilarahEmptyState(
                          ctaLabel: 'Explore profiles',
                          onCta: widget.onExplore,
                          visual: SilarahEmptyVisual.interests,
                          title: 'No interests yet',
                          subtitle:
                              'When someone sends you an interest it appears here.',
                        )
                      : _ReceivedList(
                          onOpen: _openProfile,
                          entries: state.displayReceived,
                          acceptingIds: _acceptingInterestIds,
                          processingIds: _processingInterestIds,
                          onAccept: _acceptInterest,
                          onDecline: _declineInterest,
                        ),

                  // Sent tab
                  Column(
                    children: [
                      // Supabase-authoritative quota for every member.
                      _DailyLimitBanner(state: state),

                      Expanded(
                        child: state.sent.isEmpty
                            ? SilarahEmptyState(
                                ctaLabel: 'Explore profiles',
                                onCta: widget.onExplore,
                                visual: SilarahEmptyVisual.sentInterests,
                                title: "You haven't sent any interests",
                                subtitle:
                                    'Browse profiles and send your first interest.',
                              )
                            : _SentList(
                                onOpen: _openProfile,
                                entries: state.sent,
                                onWithdraw: (entry) =>
                                    _showWithdrawDialog(entry),
                              ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _DailyLimitBanner extends StatelessWidget {
  const _DailyLimitBanner({required this.state});
  final InterestsState state;

  @override
  Widget build(BuildContext context) {
    if (state.dailyLimit <= 0) return const SizedBox.shrink();

    final sent = state.interestsSentToday;
    final limit = state.dailyLimit;
    final frac = limit > 0 ? (sent / limit).clamp(0.0, 1.0) : 0.0;
    final atLimit = state.isDailyLimitReached;

    return Padding(
      padding: const EdgeInsets.fromLTRB(AppDimensions.space24, 0,
          AppDimensions.space24, AppDimensions.space12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                atLimit ? Icons.block_rounded : Icons.favorite_outline_rounded,
                size: 14,
                color: atLimit ? AppColors.softCoral : AppColors.champagneGold,
              ),
              const SizedBox(width: AppDimensions.space6),
              Expanded(
                child: UiText(
                  context.uiCopyWith('{tier} · {sent} of {limit} sent today', {
                    'tier':
                        context.uiCopy(state.isPremium ? 'Premium' : 'Free'),
                    'sent': sent,
                    'limit': limit,
                  }),
                  style: AppTypography.caption.copyWith(
                    color:
                        atLimit ? AppColors.softCoral : AppColors.champagneGold,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              // The first label already includes both numbers. Don't squeeze
              // it into half a line at larger accessibility sizes.
              if (!atLimit &&
                  MediaQuery.sizeOf(context).width >= 360 &&
                  MediaQuery.textScalerOf(context).scale(16) <= 20) ...[
                const SizedBox(width: AppDimensions.space6),
                Flexible(
                    child: UiText(
                  context.uiCopyWith(
                      '{count} remaining', {'count': state.remainingToday}),
                  textAlign: TextAlign.end,
                  style: AppTypography.caption,
                )),
              ],
            ],
          ),
          const SizedBox(height: AppDimensions.space6),
          // Gold progress bar (3px height)
          SilarahLinearProgress(
            value: frac,
            height: 3,
            trackColor: AppColors.surfaceGlassHover,
            color: atLimit ? AppColors.softCoral : AppColors.champagneGold,
          ),
        ],
      ),
    );
  }
}

// Received list
class _ReceivedList extends StatelessWidget {
  final ValueChanged<InterestEntry> onOpen;
  const _ReceivedList({
    required this.onOpen,
    required this.entries,
    required this.onAccept,
    required this.onDecline,
    required this.acceptingIds,
    required this.processingIds,
  });
  final List<InterestEntry> entries;
  final ValueChanged<InterestEntry> onAccept;
  final ValueChanged<InterestEntry> onDecline;
  final Set<String> acceptingIds;
  final Set<String> processingIds;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimensions.space16,
        vertical: AppDimensions.space4,
      ),
      itemCount: entries.length,
      separatorBuilder: (_, __) =>
          const SizedBox(height: AppDimensions.space12),
      itemBuilder: (_, i) {
        final entry = entries[i];
        return _ReceivedTile(
          entry: entry,
          accepting: acceptingIds.contains(entry.id),
          processing: processingIds.contains(entry.id),
          onOpen: () => onOpen(entry),
          onAccept: () => onAccept(entry),
          onDecline: () => onDecline(entry),
        );
      },
    );
  }
}

class _InterestCard extends StatelessWidget {
  const _InterestCard({required this.accepted, required this.child});
  final bool accepted;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppDimensions.durationTransition,
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
            color: accepted ? AppColors.goldBorder : AppColors.cardBorder),
      ),
      child: child);
}

class _ReceivedTile extends StatelessWidget {
  const _ReceivedTile({
    required this.entry,
    required this.onOpen,
    required this.onAccept,
    required this.onDecline,
    required this.accepting,
    required this.processing,
  });
  final InterestEntry entry;
  final VoidCallback onOpen;
  final VoidCallback onAccept;
  final VoidCallback onDecline;
  final bool accepting;
  final bool processing;

  @override
  Widget build(BuildContext context) {
    final status = entry.effectiveStatus;
    final isAccepted = status == InterestStatus.accepted;
    final isPending = status == InterestStatus.pending;

    return _InterestCard(
      accepted: isAccepted,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _InterestProfile(entry: entry, onOpen: onOpen),

          // G3: Display sender's interest note
          if (InterestNote.fromWire(entry.note) case final option?) ...[
            const SizedBox(height: AppDimensions.space10),
            Container(
              width: double.infinity,
              padding: const EdgeInsetsDirectional.only(
                  start: 12, top: 3, bottom: 3),
              decoration: BoxDecoration(
                  border: BorderDirectional(
                      start: BorderSide(
                          color: AppColors.champagneGold, width: 2))),
              child: UiText.verbatim(option.label(AppLocalizations.of(context)),
                  style:
                      AppTypography.body.copyWith(height: 1.45, fontSize: 15)),
            ),
          ],

          if (isPending) _ExpiryRow(entry: entry),

          // Action buttons — pending only
          if (isPending) ...[
            const SizedBox(height: AppDimensions.space14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      padding: const EdgeInsets.symmetric(
                          vertical: 12, horizontal: 8),
                      side: BorderSide(color: AppColors.cardBorder),
                      foregroundColor: AppColors.slateMist,
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(AppDimensions.radiusButton),
                      ),
                    ),
                    onPressed: accepting || processing
                        ? null
                        : () {
                            HapticFeedback.selectionClick();
                            onDecline();
                          },
                    child: UiText(
                        AppLocalizations.of(context).interests_button_decline,
                        textAlign: TextAlign.center,
                        style: AppTypography.bodyMuted),
                  ),
                ),
                const SizedBox(width: AppDimensions.space12),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      padding: const EdgeInsets.symmetric(
                          vertical: 12, horizontal: 8),
                      backgroundColor: AppColors.champagneGold,
                      foregroundColor: AppColors.obsidianNight,
                      shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(AppDimensions.radiusButton),
                      ),
                      elevation: 0,
                    ),
                    onPressed: accepting || processing
                        ? null
                        : () {
                            HapticFeedback.mediumImpact();
                            onAccept();
                          },
                    child: accepting
                        ? SilarahActivityIndicator(
                            size: 18,
                            color:
                                AppColors.readableOn(AppColors.champagneGold),
                          )
                        : UiText(
                            AppLocalizations.of(context)
                                .interests_button_accept,
                            textAlign: TextAlign.center,
                            style: AppTypography.button.copyWith(
                                color: AppColors.readableOn(
                                    AppColors.champagneGold))),
                  ),
                ),
              ],
            ),
          ],

          if (isAccepted) _InterestChatAction(entry: entry),
        ],
      ),
    );
  }
}

class _ExpiryRow extends StatelessWidget {
  const _ExpiryRow({required this.entry});
  final InterestEntry entry;

  @override
  Widget build(BuildContext context) {
    final hours = entry.hoursRemaining;
    if (hours == null) return const SizedBox.shrink();

    final isUrgent = hours < 24;
    final color = isUrgent ? AppColors.softCoral : AppColors.expiryAmber;
    final icon =
        isUrgent ? Icons.warning_amber_rounded : Icons.access_time_rounded;
    final days = entry.daysRemaining ?? 0;
    final text = isUrgent
        ? 'Expires today'
        : context.uiCopyWith(
            days == 1 ? 'Expires in {count} day' : 'Expires in {count} days',
            {'count': days});

    return Padding(
      padding: const EdgeInsets.only(top: AppDimensions.space10),
      child: Row(
        children: [
          Icon(icon, color: color, size: 13),
          const SizedBox(width: AppDimensions.space4),
          Flexible(
              child: UiText(
            text,
            style: AppTypography.caption.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
              fontSize: 11,
            ),
          )),
        ],
      ),
    );
  }
}

// Sent list
class _SentList extends StatelessWidget {
  final ValueChanged<InterestEntry> onOpen;
  const _SentList({
    required this.onOpen,
    required this.entries,
    required this.onWithdraw,
  });
  final List<InterestEntry> entries;
  final ValueChanged<InterestEntry> onWithdraw;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimensions.space16,
        vertical: AppDimensions.space4,
      ),
      itemCount: entries.length,
      separatorBuilder: (_, __) =>
          const SizedBox(height: AppDimensions.space12),
      itemBuilder: (_, i) {
        final entry = entries[i];
        return _SentTile(
          onOpen: () => onOpen(entry),
          entry: entry,
          onWithdraw: () => onWithdraw(entry),
        );
      },
    );
  }
}

class _InterestProfile extends StatelessWidget {
  const _InterestProfile({required this.entry, required this.onOpen});
  final InterestEntry entry;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final p = entry.profile;
    final status = entry.effectiveStatus;
    final isPending = status == InterestStatus.pending;
    final isAccepted = status == InterestStatus.accepted;
    final isExpired = status == InterestStatus.expired;
    final isWithdrawn = status == InterestStatus.withdrawn;
    return SilarahPressable(
      key: ValueKey('interest-profile-${entry.id}'),
      semanticLabel:
          context.uiCopyWith('View {name} profile', {'name': p.displayName}),
      pressedScale: .98,
      onTap: onOpen,
      child: Row(children: [
        _CircleAvatar(
          photoUrl: p.photoUrl,
          borderColor:
              isAccepted ? AppColors.champagneGold : AppColors.cardBorder,
          opacity: (isWithdrawn || isExpired) ? 0.5 : 1.0,
        ),
        const SizedBox(width: AppDimensions.space12),
        Expanded(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 5,
                children: [
                  UiText.verbatim(p.displayName,
                      style: AppTypography.bodyMedium.copyWith(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        height: 1.22,
                        color: (isWithdrawn || isExpired)
                            ? AppColors.slateMist
                            : AppColors.pearlWhite,
                      )),
                  if (p.isVerified)
                    Icon(Icons.verified_rounded,
                        color: AppColors.verifiedTeal,
                        size: 18,
                        semanticLabel:
                            context.uiCopy('Profile photo verified')),
                ]),
            const SizedBox(height: 4),
            UiText.verbatim('${p.age} · ${p.cityName}',
                style: AppTypography.caption.copyWith(fontSize: 14)),
            if (p.occupation?.trim().isNotEmpty == true)
              UiText(p.occupation!, style: AppTypography.caption),
            const SizedBox(height: AppDimensions.space4),
            Wrap(
                spacing: AppDimensions.space6,
                runSpacing: AppDimensions.space4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (isAccepted)
                    _StatusPill(
                        label: '✓ Accepted', color: AppColors.champagneGold)
                  else if (isExpired)
                    _StatusPill(label: 'Expired', color: AppColors.slateMist)
                  else if (isWithdrawn)
                    _StatusPill(label: 'Withdrawn', color: AppColors.slateMist)
                  else if (!isPending)
                    _StatusPill(label: 'Declined', color: AppColors.softCoral),
                  UiText(context.uiRelativeTime(entry.timeAgo),
                      style: AppTypography.caption),
                ]),
          ],
        )),
        const SizedBox(width: 6),
        DecoratedBox(
            decoration: BoxDecoration(
                color: AppColors.champagneGold.withValues(alpha: .08),
                shape: BoxShape.circle),
            child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(Icons.chevron_right_rounded,
                    size: 20, color: AppColors.champagneGold))),
      ]),
    );
  }
}

class _SentTile extends StatelessWidget {
  const _SentTile(
      {required this.entry, required this.onOpen, required this.onWithdraw});
  final VoidCallback onOpen;
  final InterestEntry entry;
  final VoidCallback onWithdraw;

  @override
  Widget build(BuildContext context) {
    final status = entry.effectiveStatus;
    final isPending = status == InterestStatus.pending;
    final isAccepted = status == InterestStatus.accepted;

    return _InterestCard(
      accepted: isAccepted,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _InterestProfile(entry: entry, onOpen: onOpen),
          if (isPending) _ExpiryRow(entry: entry),
          if (isAccepted) _InterestChatAction(entry: entry),
          if (isPending)
            Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    onWithdraw();
                  },
                  child: UiText(context.uiCopy('Withdraw'),
                      style: AppTypography.caption
                          .copyWith(color: AppColors.softCoral)),
                )),
        ],
      ),
    );
  }
}

// An accepted interest is history. Only a current match may open a chat.
class _InterestChatAction extends StatelessWidget {
  const _InterestChatAction({required this.entry});
  final InterestEntry entry;

  @override
  Widget build(BuildContext context) {
    final active = context.select<InterestsCubit, bool>((cubit) =>
        cubit.state.matches.any((m) => m.profile.id == entry.profile.id));
    if (!active) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppDimensions.space12),
      child: SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
              side: BorderSide(color: AppColors.goldBorder),
              foregroundColor: AppColors.champagneGold,
              shape: RoundedRectangleBorder(
                  borderRadius:
                      BorderRadius.circular(AppDimensions.radiusButton)),
            ),
            icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
            label: UiText(
                AppLocalizations.of(context).discovery_handoff_open_chat,
                style: AppTypography.buttonSecondary),
            onPressed: () async {
              HapticFeedback.selectionClick();
              await openChatForProfile(context, entry.profile);
            },
          )),
    );
  }
}

class _CircleAvatar extends StatelessWidget {
  const _CircleAvatar({
    required this.borderColor,
    this.photoUrl,
    this.opacity = 1.0,
  });
  final Color borderColor;
  final String? photoUrl;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: opacity,
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppColors.surfaceGlassHover,
          border: Border.all(color: borderColor),
        ),
        child: ClipOval(
          child: photoUrl == null || photoUrl!.isEmpty
              ? Icon(
                  Icons.person_outline_rounded,
                  color: AppColors.slateMist,
                  size: 28,
                )
              : SilarahBlurImage(
                  imageUrl: photoUrl!,
                  width: 52,
                  height: 52,
                ),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(12),
      ),
      child: UiText(
        label,
        style: AppTypography.caption.copyWith(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    if (count == 0) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.champagneGold,
        borderRadius: BorderRadius.circular(AppDimensions.radiusTiny),
      ),
      child: UiText('$count', style: AppTypography.badge),
    );
  }
}
