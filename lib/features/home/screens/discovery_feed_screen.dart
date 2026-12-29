// A vertical, lazy list. Exposure and actions belong to profile IDs, never row indices.
import 'package:silarah/l10n/ui_copy.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../../core/cubits/account_standing/account_standing_cubit.dart';
import '../../../core/cubits/account_standing/account_standing_state.dart';
import '../../../core/cubits/auth/auth_cubit.dart';
import '../../../core/cubits/auth/auth_state.dart';
import '../../../core/cubits/block_report/block_report_cubit.dart';
import '../../../core/cubits/discovery/discovery_feed_cubit.dart';
import '../../../core/cubits/discovery/discovery_feed_state.dart';
import '../../../core/cubits/interests/interests_cubit.dart';
import '../../../core/cubits/interests/interests_state.dart';
import '../../../core/cubits/subscription/subscription_cubit.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/bookmark_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/cards/silarah_profile_card.dart';
import '../../../core/widgets/buttons/silarah_pressable.dart';
import '../../../core/widgets/loaders/silarah_shimmer.dart';
import '../../../core/widgets/silarah_empty_state.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../widgets/discovery_empty_state.dart';
import '../widgets/discovery_filter_bar.dart';
import '../widgets/discovery_filter_sheet.dart';
import '../widgets/interest_note_sheet.dart';
import '../widgets/notification_bell_button.dart';
import '../../../l10n/browse_copy.dart';
import '../widgets/discovery_progress.dart';
import '../widgets/viewed_profiles_button.dart';
import 'profile_detail_screen.dart';
import 'shortlist_screen.dart';
import 'chat_navigation.dart';
import 'viewed_profiles_screen.dart';
import '../../../core/router/home_tab.dart';

class DiscoveryFeedScreen extends StatefulWidget {
  const DiscoveryFeedScreen({super.key, this.onOpenTab});

  final ValueChanged<HomeTab>? onOpenTab;

  @override
  State<DiscoveryFeedScreen> createState() => _DiscoveryFeedScreenState();
}

class _DiscoveryFeedScreenState extends State<DiscoveryFeedScreen>
    with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _choosingInterest = false;
  bool _changingCard = false;
  _ProfileRequest? _openingProfile;
  // Bookmarks now use profile IDs (String) for persistence
  Set<String> _bookmarked = {};
  int _bookmarkRevision = 0;
  final Set<String> _bookmarkWritesInFlight = <String>{};
  final Map<String, Future<bool>> _seen = {};
  Future<bool> _recordSeen(String id) {
    // A recycled sliver must not write a second impression for the same listing.
    final feed = context.read<DiscoveryFeedCubit>();
    return _seen.putIfAbsent(id, () {
      final request = feed.trackCard(id);
      request.then((ok) {
        if (!ok && identical(_seen[id], request)) _seen.remove(id);
      });
      return request;
    });
  }

  final Set<String> _interestWritesInFlight = <String>{};
  Timer? _rematchCountdownTimer;
  DateTime? _nextRematchCountdownTick;
  DiscoveryFilter? _lastObservedFilter;
  String? _firstVisibleId;

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Discover stays mounted behind other routes and inactive home tabs.
    if (!TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) != true) {
      _openingProfile = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_requestNextPage);
    // The shell may have prefetched page one before this tab mounted.
    final initial = context.read<DiscoveryFeedCubit>().state;
    _lastObservedFilter = initial.activeFilter;
    _firstVisibleId = initial.profiles.firstOrNull?.profile.id;

    // Trigger initial load after first frame so cubit is available
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<DiscoveryFeedCubit>().loadInitial();
      _loadBookmarks();
      _scheduleRematchCountdown(
        context.read<DiscoveryFeedCubit>().state.profiles,
      );
    });
  }

  @override
  void dispose() {
    _rematchCountdownTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleRematchCountdown(List<FeedProfile> profiles) {
    final now = DateTime.now();
    DateTime? nextTick;
    for (final entry in profiles) {
      final availableAt = entry.profile.rematchAvailableAt;
      if (availableAt == null || !availableAt.isAfter(now)) continue;
      final remaining = availableAt.difference(now);
      final days =
          (remaining.inMilliseconds / const Duration(days: 1).inMilliseconds)
              .ceil();
      final candidate = days <= 1
          ? availableAt
          : availableAt.subtract(Duration(days: days - 1));
      if (nextTick == null || candidate.isBefore(nextTick)) {
        nextTick = candidate;
      }
    }
    if (_nextRematchCountdownTick == nextTick) return;
    _rematchCountdownTimer?.cancel();
    _nextRematchCountdownTick = nextTick;
    if (nextTick == null) return;
    final delay = nextTick.difference(now) + const Duration(milliseconds: 150);
    _rematchCountdownTimer = Timer(delay, () {
      if (!mounted) return;
      setState(() {});
      _nextRematchCountdownTick = null;
      _scheduleRematchCountdown(
        context.read<DiscoveryFeedCubit>().state.profiles,
      );
    });
  }

  Future<void> _loadBookmarks() async {
    final revision = ++_bookmarkRevision;
    try {
      final ids = await BookmarkService.load();
      if (mounted && revision == _bookmarkRevision) {
        setState(() => _bookmarked = ids);
      }
    } catch (_) {
      // Keep the last confirmed state after a transient read failure.
    }
  }

  void _requestNextPage() {
    if (!mounted ||
        _scroll.positions.length != 1 ||
        !_scroll.position.hasContentDimensions ||
        _scroll.position.extentAfter > 400) {
      return;
    }
    final feed = context.read<DiscoveryFeedCubit>();
    if (feed.state.status == FeedStatus.loaded &&
        feed.state.hasMore &&
        feed.state.failureKind == null) {
      unawaited(feed.loadMore());
    }
  }

  void _returnToTop({bool animate = false}) {
    if (_scroll.positions.length != 1 ||
        !_scroll.position.hasContentDimensions) {
      return;
    }
    if (!animate || MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(0);
    } else {
      unawaited(_scroll.animateTo(0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic));
    }
  }

  Future<void> _handleSendInterest(int index, FeedProfile fp) async {
    final profileId = fp.profile.id;
    if (_choosingInterest || _interestWritesInFlight.contains(profileId)) {
      return;
    }
    _choosingInterest = true;
    String? note;
    try {
      if (!await context.read<InterestsCubit>().canStartInterest() ||
          !mounted ||
          ModalRoute.isCurrentOf(context) != true ||
          !TickerMode.valuesOf(context).enabled) {
        return;
      }
      note =
          await showInterestNoteSheet(context, firstName: fp.profile.firstName);
    } finally {
      _choosingInterest = false;
    }
    if (note == null ||
        !mounted ||
        context.read<AccountStandingCubit>().state.blocksDiscovery ||
        context
            .read<BlockReportCubit>()
            .state
            .hiddenProfileIds
            .contains(profileId) ||
        !context
            .read<DiscoveryFeedCubit>()
            .state
            .profiles
            .any((candidate) => candidate.profile.id == profileId)) {
      return;
    }
    setState(() => _interestWritesInFlight.add(profileId));
    bool sent;
    try {
      sent = await context.read<InterestsCubit>().sendInterest(
            fp.profile,
            note: note.isNotEmpty ? note : null,
          );
    } finally {
      if (mounted) {
        setState(() => _interestWritesInFlight.remove(profileId));
      }
    }
    if (!mounted) return;
    if (!sent) {
      showInterestSendFailure(context);
      return;
    }
    HapticFeedback.mediumImpact();
  }

  Future<void> _handleBookmark(int index, FeedProfile fp) async {
    final id = fp.profile.id;
    if (_bookmarkWritesInFlight.contains(id)) return;
    final targetSaved = !_bookmarked.contains(id);
    setState(() => _bookmarkWritesInFlight.add(id));
    try {
      if (targetSaved) {
        final result = await _recordVisibleProfileView(id);
        if (!mounted) return;
        if (result == ProfileViewResult.unavailable ||
            context
                .read<BlockReportCubit>()
                .state
                .hiddenProfileIds
                .contains(id) ||
            context.read<AccountStandingCubit>().state.blocksDiscovery) {
          _showProfileUnavailable();
          return;
        }
      }
      final saved = await BookmarkService.setSaved(id, targetSaved);
      if (!mounted) return;
      ++_bookmarkRevision;
      setState(() => _bookmarked = saved);
      HapticFeedback.selectionClick();
    } catch (_) {
      if (mounted) _showProfileUnavailable();
      return;
    } finally {
      if (mounted) setState(() => _bookmarkWritesInFlight.remove(id));
    }
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: UiText(
            _bookmarked.contains(id)
                ? l10n.discovery_bookmark_saved(fp.profile.firstName)
                : l10n.discovery_bookmark_removed(fp.profile.firstName),
            style: AppTypography.body.copyWith(
              color: AppColors.readableOn(AppColors.surfaceGlassHover),
            ),
          ),
          backgroundColor: AppColors.surfaceGlassHover,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
            side: BorderSide(color: AppColors.cardBorder),
          ),
          duration: const Duration(seconds: 1),
        ),
      );
  }

  void _showProfileUnavailable() {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(const SnackBar(
        behavior: SnackBarBehavior.floating,
        content: UiText(
          'We could not open this profile. Check your connection and try again.',
        ),
      ));
  }

  Future<void> _openProfile(FeedProfile fp) async {
    final id = fp.profile.id;
    final source = ModalRoute.of(context);
    if (source == null ||
        !source.isCurrent ||
        !TickerMode.valuesOf(context).enabled ||
        _openingProfile?.id == id) {
      return;
    }

    // Claim the tap before the network check. A newer selection owns its own
    // request, even if the viewer swipes away and back to the same member.
    final request = _ProfileRequest(id);
    setState(() => _openingProfile = request);
    final feed = context.read<DiscoveryFeedCubit>();
    try {
      final result = await _recordVisibleProfileView(id);
      if (!mounted ||
          !identical(_openingProfile, request) ||
          !source.isCurrent ||
          !TickerMode.valuesOf(context).enabled ||
          feed.isClosed ||
          !identical(context.read<DiscoveryFeedCubit>(), feed) ||
          context.read<AccountStandingCubit>().state.blocksDiscovery ||
          context
              .read<BlockReportCubit>()
              .state
              .hiddenProfileIds
              .contains(id)) {
        return;
      }
      final current = feed.state.profiles
          .where((entry) => entry.profile.id == id)
          .firstOrNull;
      if (current == null) return;
      if (result == ProfileViewResult.unavailable) {
        _showProfileUnavailable();
        return;
      }

      setState(() => _openingProfile = null);
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ProfileDetailScreen(
            profile: current.profile,
            heroTag: 'profile_photo_$id',
          ),
        ),
      );
    } finally {
      if (mounted && identical(_openingProfile, request)) {
        setState(() => _openingProfile = null);
      }
    }
    if (mounted && !feed.isClosed) {
      unawaited(_loadBookmarks());
      await feed.recoverPublicPhotos(openedId: id);
    }
  }

  Future<ProfileViewResult> _recordVisibleProfileView(String profileUserId) =>
      context.read<DiscoveryFeedCubit>().recordProfileView(profileUserId);

  void _switch(DiscoveryLane lane) {
    _openingProfile = null;
    _returnToTop();
    unawaited(context.read<DiscoveryFeedCubit>().switchLane(lane));
  }

  Future<void> _toggleHidden(String id, DiscoveryLane lane) async {
    if (_changingCard || !mounted) return;
    final cubit = context.read<DiscoveryFeedCubit>();
    if (cubit.state.lane != lane ||
        !cubit.state.profiles.any((p) => p.profile.id == id)) {
      return;
    }
    _changingCard = true;
    final restore = lane == DiscoveryLane.passed;
    final ok = await cubit.trackCard(id, action: restore ? 'restore' : 'pass');
    _changingCard = false;
    if (!mounted) return;
    if (!ok) {
      _showProfileUnavailable();
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: UiText.verbatim((restore
              ? BrowseText.restored
              : BrowseText.hiddenNotice)(context)),
          action: restore
              ? null
              : SnackBarAction(
                  label: BrowseText.restore(context),
                  onPressed: () async {
                    if (await cubit.trackCard(id, action: 'restore') &&
                        mounted) {
                      _switch(DiscoveryLane.fresh);
                    }
                  })));
  }

  // Build
  @override
  Widget build(BuildContext context) {
    super.build(context);
    final interests = context.watch<InterestsCubit>().state;
    final gender = context.select<AuthCubit, String>((cubit) {
      final auth = cubit.state;
      return auth is AuthAuthenticated ? (auth.gender ?? '') : '';
    });
    final canMessage = context.select<SubscriptionCubit, bool>(
      (cubit) => cubit.state.canMessage(gender),
    );
    final hiddenProfileIds = context.select<BlockReportCubit, Set<String>>(
      (cubit) => cubit.state.hiddenProfileIds,
    );
    // A suspended, banned or deactivated member gets no profiles from the
    // server and cannot send interests, so cards cached from before the
    // restriction must not stay on screen with a working-looking button.
    final access = context.select(
      (AccountStandingCubit cubit) => (
        blocked: cubit.state.blocksDiscovery,
        restricted: cubit.state.isRestricted,
        paused: cubit.state.kind == AccountStandingKind.paused,
      ),
    );
    return MultiBlocListener(
      listeners: [
        BlocListener<InterestsCubit, InterestsState>(
          listenWhen: (previous, current) =>
              current.matches.length > previous.matches.length,
          listener: (context, current) {
            final ids = {for (final m in current.matches) m.profile.id};
            unawaited(
                context.read<DiscoveryFeedCubit>().revealPhotosForMatches(ids));
          },
        ),
        BlocListener<AccountStandingCubit, AccountStandingState>(
          listenWhen: (previous, current) =>
              current.kind != AccountStandingKind.unavailable &&
              previous.blocksDiscovery != current.blocksDiscovery,
          listener: (context, standing) {
            _returnToTop();
            final feed = context.read<DiscoveryFeedCubit>();
            if (standing.blocksDiscovery) {
              feed.discardViewerCards();
            } else {
              unawaited(feed.refreshAfterViewerPublication());
            }
          },
        ),
      ],
      child: BlocConsumer<DiscoveryFeedCubit, DiscoveryFeedState>(
        listenWhen: (previous, current) =>
            previous.lane != current.lane ||
            (previous.status == FeedStatus.refreshing &&
                current.status == FeedStatus.loaded) ||
            previous.activeFilter != current.activeFilter ||
            previous.profiles != current.profiles,
        listener: (context, state) {
          final pending = _openingProfile;
          if (pending != null &&
              (_lastObservedFilter != state.activeFilter ||
                  !state.profiles.any((p) => p.profile.id == pending.id))) {
            _openingProfile = null;
          }
          if (_lastObservedFilter != state.activeFilter ||
              state.status == FeedStatus.loading ||
              (state.status == FeedStatus.loaded &&
                  state.profiles.isNotEmpty &&
                  _firstVisibleId != state.profiles.first.profile.id)) {
            _lastObservedFilter = state.activeFilter;
            _returnToTop();
          }
          if (state.status == FeedStatus.loading ||
              state.lane != DiscoveryLane.fresh) {
            _seen.clear();
          } else if (_seen.isNotEmpty) {
            final ids = state.profiles.map((row) => row.profile.id).toSet();
            _seen.removeWhere((id, _) => !ids.contains(id));
          }
          _firstVisibleId = state.profiles.firstOrNull?.profile.id;
          _scheduleRematchCountdown(state.profiles);
          if (state.status == FeedStatus.loaded && state.hasMore) {
            WidgetsBinding.instance
                .addPostFrameCallback((_) => _requestNextPage());
          }
        },
        builder: (context, feedState) {
          if (access.blocked && !access.restricted) {
            return SilarahEmptyState(
              key: const ValueKey('discovery-paused-or-missing-photo'),
              visual: SilarahEmptyVisual.neutral,
              title: access.paused ? 'Profile paused' : 'Profile not live yet',
              subtitle: access.paused
                  ? 'You are hidden from discovery. Resume whenever you are ready—your profile information and matches remain intact.'
                  : 'Add an approved profile photo before browsing discovery.',
            );
          }
          final restricted = access.restricted;
          final visible = feedState.profiles
              .where((p) => !hiddenProfileIds.contains(p.profile.id))
              .toList();
          final lane = feedState.lane;
          return NotificationListener<ScrollStartNotification>(
              onNotification: (n) {
                if (n.depth == 0 &&
                    n.metrics.axis == Axis.vertical &&
                    _openingProfile != null) {
                  setState(() => _openingProfile = null);
                }
                return false;
              },
              child: RefreshIndicator(
                  color: AppColors.champagneGold,
                  backgroundColor: AppColors.obsidianNight,
                  onRefresh: () async {
                    await context
                        .read<DiscoveryFeedCubit>()
                        .loadInitial(force: true);
                  },
                  child: CustomScrollView(
                    key: const Key('discovery-list'),
                    controller: _scroll,
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppDimensions.space24,
                            AppDimensions.space16,
                            AppDimensions.space24,
                            AppDimensions.space12,
                          ),
                          child: Row(
                            children: [
                              if (lane == DiscoveryLane.fresh)
                                Expanded(
                                    child: Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: UiText.verbatim(
                                            Localizations.localeOf(context)
                                                        .languageCode ==
                                                    'ar'
                                                ? 'سيلارا'
                                                : 'Silarah',
                                            textScaler: TextScaler.noScaling,
                                            style: AppTypography.bodyMedium
                                                .copyWith(
                                                    fontSize: 29,
                                                    fontWeight: FontWeight.w700,
                                                    letterSpacing: -.8))))
                              else ...[
                                BackButton(
                                    onPressed: () =>
                                        _switch(DiscoveryLane.fresh)),
                                Expanded(
                                    child: UiText.verbatim(
                                        (lane == DiscoveryLane.revisit
                                            ? BrowseText.revisit
                                            : BrowseText.hidden)(context),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTypography.body)),
                              ],
                              if (!restricted) ...[
                                const ViewedProfilesButton(highlighted: false),
                                const SizedBox(width: 6),
                                _NotificationButton(),
                                DiscoveryOptions(lane: lane, onSwitch: _switch),
                              ],
                            ],
                          ),
                        ),
                      ),

                      // Filter bar
                      SliverToBoxAdapter(
                          child: DiscoveryFilterBar(onSaved: () async {
                        await Navigator.of(context).push<void>(
                            MaterialPageRoute(
                                builder: (_) => const ShortlistScreen.saved()));
                        if (mounted) await _loadBookmarks();
                      })),
                      const SliverToBoxAdapter(
                          child: SizedBox(height: AppDimensions.space16)),

                      if (restricted)
                        const SliverFillRemaining(
                            hasScrollBody: false,
                            child: SilarahEmptyState(
                              key: ValueKey('discovery-restricted'),
                              visual: SilarahEmptyVisual.neutral,
                              title: 'Discovery unavailable',
                              subtitle:
                                  'Profiles are hidden while your account is restricted. Support can review this decision.',
                            ))
                      else
                        ..._feedSlivers(
                            feedState, interests, canMessage, visible),
                    ],
                  )));
        },
      ),
    );
  }

  List<Widget> _feedSlivers(DiscoveryFeedState feedState,
      InterestsState interests, bool canMessage, List<FeedProfile> profiles) {
    final cubit = context.read<DiscoveryFeedCubit>();
    final lane = feedState.lane;
    final loadingMore = feedState.status == FeedStatus.loadingMore;
    if (feedState.status == FeedStatus.initial ||
        feedState.status == FeedStatus.loading) {
      return [SliverToBoxAdapter(child: _InitialShimmer())];
    }
    if (feedState.status == FeedStatus.error) {
      return [
        SliverFillRemaining(
            child: _DiscoveryError(
                kind: feedState.failureKind ?? DiscoveryFailureKind.unavailable,
                message: feedState.errorMessage ??
                    'Profiles are temporarily unavailable. Please try again.',
                onRetry: () => cubit.loadInitial(force: true)))
      ];
    }
    if (profiles.isEmpty) {
      return [
        SliverFillRemaining(
            child: lane == DiscoveryLane.fresh
                ? _EmptyFeed(filter: feedState.activeFilter)
                : DiscoveryFinish(
                    lane: lane,
                    onSwitch: _switch,
                    onAdjust: () => showDiscoveryFilterSheet(context,
                        initial: feedState.activeFilter)))
      ];
    }
    final indices = {
      for (var i = 0; i < profiles.length; i++) profiles[i].profile.id: i
    };
    return [
      if (feedState.status == FeedStatus.refreshing)
        SliverToBoxAdapter(
            child: SilarahLinearProgress(
                height: 1.5,
                color: AppColors.champagneGold,
                trackColor: AppColors.transparent)),
      if (feedState.failureKind != null)
        SliverToBoxAdapter(
            child: _DiscoveryConnectionNotice(
                kind: feedState.failureKind!,
                message: feedState.errorMessage ?? '',
                onRetry: () => cubit.loadInitial(force: true))),
      SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          sliver: SliverList.builder(
              itemCount: profiles.length,
              findChildIndexCallback: (key) =>
                  key is ValueKey<String> ? indices[key.value] : null,
              itemBuilder: (context, index) {
                final fp = profiles[index];
                final p = fp.profile;
                final action = _profileAction(index, fp, interests, canMessage);
                return DiscoveryExposure(
                    key: ValueKey<String>(p.id),
                    profileId: lane == DiscoveryLane.fresh &&
                            (feedState.status == FeedStatus.loaded ||
                                loadingMore)
                        ? p.id
                        : null,
                    onSeen: _recordSeen,
                    child: Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          if (fp.isWildCard)
                            Padding(
                                padding: const EdgeInsets.only(bottom: 7),
                                child: _WildCardLabel()),
                          SilarahProfileCard(
                            displayName: p.displayName,
                            age: p.age,
                            cityName: p.cityName,
                            sect: p.sect,
                            deenLevel: p.deenLevel,
                            profession: p.occupation,
                            photoUrl: p.photoUrl,
                            blurhash: p.blurhash,
                            photoCount: p.photoCount,
                            isPhotoPrivate: p.isPhotoPrivate,
                            isVerified: p.isVerified,
                            isGuardianManaged: p.isGuardianProfile,
                            lastActiveLabel: cubit.isEarlier(p.id)
                                ? BrowseText.earlier(context)
                                : cubit.isUpdated(p.id)
                                    ? BrowseText.updated(context)
                                    : _localizedLastActive(
                                        context, fp.lastActiveAt),
                            isBookmarked: _bookmarked.contains(p.id),
                            opening: _openingProfile?.id == p.id,
                            saving: _bookmarkWritesInFlight.contains(p.id),
                            interestActionLabel: action.label,
                            isInterestActionEnabled: action.onTap != null,
                            previousMatchLabel: p.previousMatchAt == null ||
                                    interests.interactionWith(p.id) ==
                                        ProfileInteractionState.matched ||
                                    p.relationshipState == 'matched'
                                ? null
                                : AppLocalizations.of(context)
                                    .discovery_previous_match(
                                        MaterialLocalizations.of(context)
                                            .formatMediumDate(
                                                p.previousMatchAt!.toLocal())),
                            photoHeroTag: 'profile_photo_${p.id}',
                            onTap: () => _openProfile(fp),
                            onSendInterest: action.onTap,
                            onBookmark: () => _handleBookmark(index, fp),
                            hideLabel: (lane == DiscoveryLane.passed
                                ? BrowseText.restore
                                : BrowseText.pass)(context),
                            onHide: feedState.status != FeedStatus.loaded
                                ? null
                                : () => _toggleHidden(p.id, lane),
                          ),
                        ])));
              })),
      if (loadingMore) SliverToBoxAdapter(child: _InitialShimmer()),
      if (!feedState.hasMore && profiles.length > 2)
        SliverToBoxAdapter(
            child: Center(
                child: TextButton.icon(
                    onPressed: () => _returnToTop(animate: true),
                    icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                    label: UiText.verbatim(BrowseText.restart(context))))),
    ];
  }

  String _localizedLastActive(BuildContext context, DateTime? lastActiveAt) {
    if (lastActiveAt == null) return '';
    final difference = DateTime.now().difference(lastActiveAt);
    if (difference.inMinutes < 5) return context.uiCopy('Online now');
    if (difference.inMinutes < 60) {
      return context.uiMinutesAgo(difference.inMinutes);
    }
    if (difference.inHours < 24) return context.uiHoursAgo(difference.inHours);
    return context.uiDaysAgo(difference.inDays);
  }

  _DiscoveryProfileAction _profileAction(
    int index,
    FeedProfile profile,
    InterestsState interests,
    bool canMessage,
  ) {
    final l10n = AppLocalizations.of(context);
    if (_interestWritesInFlight.contains(profile.profile.id)) {
      return const _DiscoveryProfileAction(label: 'Sending...');
    }
    var interaction = interests.interactionWith(profile.profile.id);
    final hasLocalRelationshipRecord = interests.matches.any(
          (entry) => entry.profile.id == profile.profile.id,
        ) ||
        interests.received.any(
          (entry) => entry.profile.id == profile.profile.id,
        ) ||
        interests.sent.any(
          (entry) => entry.profile.id == profile.profile.id,
        );
    if (interaction == ProfileInteractionState.none &&
        !hasLocalRelationshipRecord) {
      interaction = switch (profile.profile.relationshipState) {
        'pending_sent' => ProfileInteractionState.pendingSent,
        'pending_received' => ProfileInteractionState.pendingReceived,
        'matched' => ProfileInteractionState.matched,
        _ => ProfileInteractionState.none,
      };
    }
    switch (interaction) {
      case ProfileInteractionState.pendingSent:
        return const _DiscoveryProfileAction(label: 'Interest Sent');
      case ProfileInteractionState.pendingReceived:
        return _DiscoveryProfileAction(
          label: 'Review Interest',
          onTap: widget.onOpenTab == null
              ? null
              : () => widget.onOpenTab?.call(HomeTab.interests),
        );
      case ProfileInteractionState.matched:
        // The server decides access: a paying man whose entitlement has
        // not loaded yet opens the chat, and only a real
        // subscription_required shows the messaging paywall.
        return _DiscoveryProfileAction(
          label: canMessage ? 'Open Chat' : 'Unlock Chat',
          onTap: () => openChatForProfile(context, profile.profile),
        );
      case ProfileInteractionState.none:
        final cooldownDays = profile.profile.rematchCooldownDaysRemaining;
        if (cooldownDays != null) {
          return _DiscoveryProfileAction(
            label: l10n.discovery_rematch_days(cooldownDays),
          );
        }
        return _DiscoveryProfileAction(
          label: profile.profile.isRematchCandidate
              ? 'Send Interest Again'
              : 'Send Interest',
          onTap: () => _handleSendInterest(index, profile),
        );
    }
  }
}

class _DiscoveryProfileAction {
  const _DiscoveryProfileAction({required this.label, this.onTap});

  final String label;
  final VoidCallback? onTap;
}

class _DiscoveryError extends StatelessWidget {
  const _DiscoveryError({
    required this.kind,
    required this.message,
    required this.onRetry,
  });

  final DiscoveryFailureKind kind;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final title = switch (kind) {
      DiscoveryFailureKind.offline => "You're offline",
      DiscoveryFailureKind.unavailable => 'Profiles unavailable',
      DiscoveryFailureKind.profileNotReady => 'Profile not live yet',
      DiscoveryFailureKind.authenticationRequired => 'Sign in required',
    };
    return SilarahEmptyState(
      visual: SilarahEmptyVisual.connection,
      title: title,
      subtitle: message,
      ctaLabel: kind == DiscoveryFailureKind.offline
          ? 'Check connection'
          : 'Try again',
      onCta: onRetry,
    );
  }
}

class _DiscoveryConnectionNotice extends StatelessWidget {
  const _DiscoveryConnectionNotice({
    required this.kind,
    required this.message,
    required this.onRetry,
  });

  final DiscoveryFailureKind kind;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final offline = kind == DiscoveryFailureKind.offline;
    return Semantics(
      liveRegion: true,
      button: true,
      label: context.uiCopy(message),
      child: SilarahPressable(
        onTap: onRetry,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated.withValues(alpha: .96),
            borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
            border: Border.all(
              color: offline ? AppColors.softCoral : AppColors.goldBorder,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimensions.space12,
              vertical: AppDimensions.space8,
            ),
            child: Row(
              children: [
                Icon(
                  offline
                      ? Icons.cloud_off_rounded
                      : Icons.sync_problem_rounded,
                  size: AppDimensions.iconSizeSmall,
                  color:
                      offline ? AppColors.softCoral : AppColors.champagneGold,
                ),
                const SizedBox(width: AppDimensions.space8),
                Expanded(
                  child: UiText(
                    message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.caption,
                  ),
                ),
                Icon(
                  Icons.refresh_rounded,
                  size: AppDimensions.iconSizeSmall,
                  color: AppColors.slateMist,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Wild-card Label
class _WildCardLabel extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      key: const ValueKey('discovery-suggestion-label'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimensions.space12,
        vertical: AppDimensions.space4,
      ),
      decoration: BoxDecoration(
        color: AppColors.champagneGold.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(AppDimensions.radiusChip),
        border:
            Border.all(color: AppColors.champagneGold.withValues(alpha: 0.5)),
      ),
      child: UiText.verbatim(
        l10n.discovery_wildcard_label,
        textAlign: TextAlign.center,
        style: AppTypography.captionMedium.copyWith(
          color: AppColors.champagneGold,
          fontSize: 12,
        ),
      ),
    );
  }
}

// Notification Button
class _NotificationButton extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return NotificationBellButton(
      onTap: () {
        HapticFeedback.selectionClick();
        context.push(AppRoutes.notifications);
      },
    );
  }
}

class _ProfileRequest {
  _ProfileRequest(this.id);
  final String id;
}

class _InitialShimmer extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Semantics(
          label: context.uiCopy('Preparing profile recommendations'),
          child: SilarahBreathing(
              builder: (_, pulse) => Container(
                  height: 212,
                  decoration: BoxDecoration(
                      color: Color.lerp(AppColors.surfaceGlass,
                          AppColors.surfaceGlassHover, pulse),
                      borderRadius: BorderRadius.circular(18))))));
}

// Empty Feed State
class _EmptyFeed extends StatelessWidget {
  const _EmptyFeed({required this.filter});

  final DiscoveryFilter filter;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<DiscoveryFeedCubit>();
    if (!filter.isAcrossIndia) {
      return Center(
          child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                UiText.verbatim(BrowseText.empty(context),
                    style: AppTypography.screenTitle,
                    textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(
                    onPressed: () => cubit.applyFilter(filter.acrossIndia()),
                    child: UiText.verbatim(BrowseText.allIndia(context))),
                TextButton(
                    onPressed: () =>
                        showDiscoveryFilterSheet(context, initial: filter),
                    child: UiText.verbatim(BrowseText.adjust(context))),
              ])));
    }
    return DiscoveryEmptyState(
      filter: filter,
      onRefresh: () => cubit.loadInitial(force: true),
      onClearFilters: cubit.clearFilters,
      onAdjustFilters: (section) => showDiscoveryFilterSheet(
        context,
        initial: filter,
        scrollToSection: section,
      ),
      onViewHistory: () => ViewedProfilesScreen.open(context),
    );
  }
}
