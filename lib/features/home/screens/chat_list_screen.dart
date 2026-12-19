import 'package:silarah/core/cubits/notifications/notifications_cubit.dart';
// SILARAH — Chat List (Step 8 — Complete)
//
//   • Sorted by most recent message
//   • Unread → gold left border + heavier name weight + gold badge
//   • Avatar placeholder + name + last message preview + time
//   • Empty state with encouraging message
import 'package:silarah/l10n/ui_copy.dart';
import 'package:silarah/l10n/member_copy.dart';
import 'package:silarah/features/pilot/pilot_copy.dart';
import 'package:silarah/features/pilot/match_tools.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/cubits/chat/chat_cubit.dart';
import '../../../core/cubits/chat/chat_state.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_curves.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/buttons/silarah_pressable.dart';
import '../../../core/widgets/loaders/silarah_blur_image.dart';
import '../../../core/widgets/silarah_empty_state.dart';
import '../../../core/widgets/overlays/silarah_dialog.dart';
import '../../../l10n/generated/app_localizations.dart';
import 'chat_navigation.dart';

class ChatListScreen extends StatefulWidget {
  const ChatListScreen({super.key, this.onViewInterests});
  final VoidCallback? onViewInterests;

  @override
  State<ChatListScreen> createState() => _ChatListScreenState();
}

class _ChatListScreenState extends State<ChatListScreen>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  bool _isSearching = false;
  String _searchQuery = '';
  final Set<String> _revealedConversationIds = {};

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshInbox());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshInbox();
    }
  }

  void _refreshInbox() {
    if (!mounted) return;
    unawaited(context.read<ChatCubit>().refreshIfChanged());
  }

  Future<void> _confirmDeleteConversation(Conversation conversation) async {
    final confirmed = await showSilarahDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: UiText(context.uiCopy('Delete this chat?'),
            style: AppTypography.bodyMedium),
        content: UiText(
          context.uiCopy(
              'This removes the conversation only from your inbox. The other person keeps their copy, and safety records are retained.'),
          style: AppTypography.bodyMuted,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: UiText(context.uiCopy('Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: UiText(
              context.uiCopy('Delete chat'),
              style: AppTypography.button.copyWith(color: AppColors.softCoral),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final hidden =
        await context.read<ChatCubit>().hideConversation(conversation.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: UiText(hidden
            ? 'Chat removed from your inbox.'
            : 'Unable to delete this chat. Please try again.'),
        behavior: SnackBarBehavior.floating,
      ));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final introductions = pilotEnabled
        ? context.select<NotificationsCubit, Set<String>>(
            (n) => n.state.unreadIntroductions)
        : const <String>{};
    return BlocBuilder<ChatCubit, ChatState>(
      builder: (context, state) {
        final totalUnread = state.totalUnread + introductions.length;
        final l10n = AppLocalizations.of(context);
        final query = _searchQuery.trim().toLowerCase();
        final conversations = state.sortedConversations.where((conversation) {
          if (query.isEmpty) return true;
          return conversation.matchName.toLowerCase().contains(query) ||
              conversation.matchLastInitial.toLowerCase().contains(query) ||
              conversation.lastMessagePreview.toLowerCase().contains(query);
        }).toList();

        return Column(
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppDimensions.space24,
                AppDimensions.space16,
                AppDimensions.space24,
                AppDimensions.space16,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: AppDimensions.durationTransition,
                      switchInCurve: AppCurves.reveal,
                      switchOutCurve: AppCurves.transition,
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, 0.16),
                            end: Offset.zero,
                          ).animate(animation),
                          child: child,
                        ),
                      ),
                      child: _isSearching
                          ? TextField(
                              key: const ValueKey('message_search'),
                              autofocus: true,
                              onChanged: (value) =>
                                  setState(() => _searchQuery = value),
                              style: AppTypography.body,
                              cursorColor: AppColors.champagneGold,
                              decoration: InputDecoration(
                                hintText: l10n.chat_searchHint,
                                hintStyle: AppTypography.body.copyWith(
                                  color: AppColors.slateMist,
                                ),
                                isDense: true,
                                filled: true,
                                fillColor: AppColors.surfaceGlass,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: AppDimensions.space12,
                                  vertical: AppDimensions.space12,
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(
                                      AppDimensions.radiusButton),
                                  borderSide:
                                      BorderSide(color: AppColors.cardBorder),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(
                                      AppDimensions.radiusButton),
                                  borderSide:
                                      BorderSide(color: AppColors.goldBorder),
                                ),
                              ),
                            )
                          : Align(
                              key: const ValueKey('messages_title'),
                              alignment: AlignmentDirectional.centerStart,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: AlignmentDirectional.centerStart,
                                child: UiText(
                                  context.uiCopy('Chat'),
                                  style: AppTypography.screenTitle,
                                  maxLines: 1,
                                ),
                              ),
                            ),
                    ),
                  ),
                  // The title is already Expanded; a Spacer here took half the
                  // width and wrapped "Messages" mid-word beside the badge.
                  const SizedBox(width: AppDimensions.space8),
                  // Total unread badge on header
                  if (totalUnread > 0)
                    Container(
                      margin:
                          const EdgeInsets.only(right: AppDimensions.space12),
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppDimensions.space8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.champagneGold,
                        borderRadius:
                            BorderRadius.circular(AppDimensions.radiusTiny),
                      ),
                      child: UiText(
                        context.uiCopyWith(
                            '{count} unread', {'count': totalUnread}),
                        style: AppTypography.badge.copyWith(fontSize: 11),
                      ),
                    ),
                  if (_isSearching || state.sortedConversations.isNotEmpty)
                    SilarahPressable(
                      semanticLabel:
                          _isSearching ? 'Close search' : 'Search messages',
                      onTap: () {
                        setState(() {
                          if (_isSearching) _searchQuery = '';
                          _isSearching = !_isSearching;
                        });
                      },
                      child: AnimatedContainer(
                        duration: AppDimensions.durationTransition,
                        curve: AppCurves.transition,
                        width: AppDimensions.minTouchTarget,
                        height: AppDimensions.minTouchTarget,
                        decoration: BoxDecoration(
                          color: AppColors.surfaceGlass,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _isSearching
                                ? AppColors.goldBorder
                                : AppColors.cardBorder,
                          ),
                        ),
                        child: Icon(
                          _isSearching
                              ? Icons.close_rounded
                              : Icons.search_rounded,
                          color: AppColors.slateMist,
                          size: AppDimensions.iconSizeLarge,
                        ),
                      ),
                    ),
                ],
              ),
            ),

            Expanded(
              child: RefreshIndicator(
                onRefresh: () => context
                    .read<ChatCubit>()
                    .loadConversations(showLoading: false, force: true),
                child: conversations.isEmpty
                    ? CustomScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: _ChatEmptyState(
                                hasSearchQuery: query.isNotEmpty,
                                onViewInterests: _isSearching
                                    ? null
                                    : widget.onViewInterests),
                          )
                        ],
                      )
                    : ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppDimensions.space24,
                          vertical: AppDimensions.space4,
                        ),
                        itemCount: conversations.length,
                        separatorBuilder: (_, __) =>
                            const SizedBox(height: AppDimensions.space8),
                        itemBuilder: (_, i) {
                          final conv = conversations[i];
                          final shouldReveal =
                              _revealedConversationIds.add(conv.id);
                          return _ConversationEntrance(
                            key: ValueKey('conversation_${conv.id}'),
                            animate: shouldReveal,
                            delay: Duration(milliseconds: (i.clamp(0, 5)) * 45),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _ConversationTile(
                                    conversation: conv,
                                    messagingSuspended: state.isSuspended,
                                    onDelete: conv.isMatchClosed
                                        ? () => _confirmDeleteConversation(conv)
                                        : null,
                                    onTap: () => openChatById(context, conv.id),
                                  ),
                                  if (pilotEnabled &&
                                      !conv.isMatchClosed &&
                                      !conv.memberUnavailable &&
                                      !state.isSuspended)
                                    Align(
                                        alignment:
                                            AlignmentDirectional.centerEnd,
                                        child: TextButton.icon(
                                            onPressed: () => Navigator.push(
                                                context,
                                                MaterialPageRoute<void>(
                                                    builder: (_) => MatchTools(
                                                        pair: conv.id,
                                                        name:
                                                            conv.displayName))),
                                            icon: Badge(
                                                isLabelVisible:
                                                    introductions.contains(
                                                        'silarah://before-nikah/${conv.id}'),
                                                child: const Icon(
                                                    Icons.forum_outlined,
                                                    size: 18)),
                                            label: UiText.verbatim(PilotText.questions(context)))),
                                ]),
                          );
                        },
                      ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ConversationEntrance extends StatefulWidget {
  const _ConversationEntrance({
    super.key,
    required this.animate,
    required this.delay,
    required this.child,
  });

  final bool animate;
  final Duration delay;
  final Widget child;

  @override
  State<_ConversationEntrance> createState() => _ConversationEntranceState();
}

class _ConversationEntranceState extends State<_ConversationEntrance> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _visible = !widget.animate;
    if (widget.animate) {
      Future<void>.delayed(widget.delay, () {
        if (mounted) setState(() => _visible = true);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    return AnimatedSlide(
      offset: _visible || reduceMotion ? Offset.zero : const Offset(0, 0.08),
      duration: reduceMotion ? Duration.zero : AppDimensions.durationReveal,
      curve: AppCurves.reveal,
      child: AnimatedOpacity(
        opacity: _visible || reduceMotion ? 1 : 0,
        duration: reduceMotion ? Duration.zero : AppDimensions.durationReveal,
        curve: AppCurves.reveal,
        child: widget.child,
      ),
    );
  }
}

// Conversation tile
class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.conversation,
    required this.onTap,
    this.onDelete,
    this.messagingSuspended = false,
  });
  final Conversation conversation;

  /// A suspension also locks message content. It must read as a
  /// restriction, never as "buy Premium" (women message free, and paying
  /// men already have Premium).
  final bool messagingSuspended;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final hasUnread = conversation.unreadCount > 0;
    final isClosed = conversation.isMatchClosed;
    // A reported chat never tells the reported member who closed it.
    final reportedClosure =
        conversation.closureMessage == 'message_report_submitted';
    final closedLabel = conversation.closedByMe == true
        ? context.uiCopy('Ended by you')
        : conversation.closedByMe == false && !reportedClosure
            ? context.uiCopy('Ended by them')
            : context.uiCopy('Conversation ended');

    // ClipRRect + Stack solves the Flutter limitation where non-uniform border
    // widths (left=3, others=1) combined with borderRadius prevent children
    // from painting. The gold left accent is now a Positioned strip in a Stack.
    return SilarahPressable(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: AppDimensions.durationTransition,
          decoration: BoxDecoration(
            color: hasUnread
                ? AppColors.surfaceElevated
                : isClosed
                    ? AppColors.surfaceMid
                    : AppColors.surfaceGlass,
            border: Border.all(
              color: hasUnread
                  ? AppColors.champagneGold.withValues(alpha: .6)
                  : isClosed
                      ? AppColors.divider
                      : AppColors.cardBorder.withValues(alpha: .7),
            ),
          ),
          child: Stack(
            children: [
              // Gold leading accent bar — animates in/out for unread state
              AnimatedPositionedDirectional(
                duration: AppDimensions.durationTransition,
                top: 0,
                bottom: 0,
                start: 0,
                width: hasUnread ? 3.0 : 0.0,
                child: AnimatedContainer(
                  duration: AppDimensions.durationTransition,
                  color:
                      hasUnread ? AppColors.champagneGold : Colors.transparent,
                ),
              ),

              // Tile content
              Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  // Shift content in from the start to clear the accent bar
                  hasUnread ? 15 : 12, 10, 12, 10,
                ),
                child: Row(
                  children: [
                    // Avatar
                    AnimatedContainer(
                      duration: AppDimensions.durationTransition,
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.surfaceGlassHover,
                        border: Border.all(
                          color: hasUnread
                              ? AppColors.champagneGold
                              : AppColors.cardBorder,
                        ),
                      ),
                      child: ClipOval(
                        child: conversation.photoUrl == null ||
                                conversation.photoUrl!.isEmpty
                            ? Icon(
                                Icons.person_outline_rounded,
                                color: AppColors.slateMist,
                                size: 26,
                              )
                            : SilarahBlurImage(
                                imageUrl: conversation.photoUrl!,
                                width: 44,
                                height: 44,
                              ),
                      ),
                    ),
                    const SizedBox(width: AppDimensions.space12),

                    // Name + message preview
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          UiText(
                            conversation.displayName,
                            style: hasUnread
                                ? AppTypography.bodyMedium
                                : AppTypography.body,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: AppDimensions.space4),
                          ListenableBuilder(
                              listenable: context.read<ChatCubit>().drafts,
                              builder: (context, child) {
                                final drafts = context.read<ChatCubit>().drafts;
                                if (isClosed ||
                                    conversation.contentLocked ||
                                    messagingSuspended ||
                                    !drafts.has(conversation.id)) {
                                  return child!;
                                }
                                return Row(children: [
                                  Icon(Icons.edit_outlined,
                                      color: AppColors.verifiedTeal, size: 15),
                                  const SizedBox(width: 5),
                                  Flexible(
                                      child: UiText.verbatim(
                                          MemberCopy.draft(context),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTypography.caption.copyWith(
                                              color: AppColors.verifiedTeal,
                                              fontWeight: FontWeight.w600))),
                                ]);
                              },
                              child: UiText(
                                messagingSuspended && conversation.contentLocked
                                    ? 'Messaging is temporarily restricted on this account.'
                                    : conversation.lastMessagePreview,
                                style: AppTypography.caption.copyWith(
                                  fontWeight: hasUnread
                                      ? FontWeight.w500
                                      : FontWeight.w400,
                                  color: hasUnread
                                      ? AppColors.pearlWhite
                                          .withValues(alpha: 0.7)
                                      : AppColors.slateMist,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )),
                          if (isClosed) ...[
                            const SizedBox(height: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.surfacePressed,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.history_rounded,
                                    color: AppColors.slateMist,
                                    size: 12,
                                  ),
                                  const SizedBox(width: 4),
                                  UiText(
                                    closedLabel,
                                    style: AppTypography.badge.copyWith(
                                      color: AppColors.slateMist,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: AppDimensions.space8),

                    // Time + unread count badge
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        UiText(
                          context.uiRelativeTime(conversation.lastMessageTime),
                          style: AppTypography.caption.copyWith(
                            color: hasUnread
                                ? AppColors.champagneGold
                                : AppColors.slateMist,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: AppDimensions.space6),
                        if (hasUnread)
                          Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: AppColors.champagneGold,
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: UiText(
                                '${conversation.unreadCount}',
                                style:
                                    AppTypography.badge.copyWith(fontSize: 11),
                              ),
                            ),
                          )
                        else if (onDelete != null)
                          SizedBox(
                            width: 28,
                            height: 22,
                            child: PopupMenuButton<String>(
                              padding: EdgeInsets.zero,
                              tooltip: context.uiCopy('Chat options'),
                              color: AppColors.surfaceElevated,
                              icon: Icon(
                                Icons.more_horiz_rounded,
                                color: AppColors.slateMist,
                                size: 20,
                              ),
                              itemBuilder: (_) => [
                                PopupMenuItem<String>(
                                  value: 'delete',
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.delete_outline_rounded,
                                        color: AppColors.softCoral,
                                        size: 18,
                                      ),
                                      const SizedBox(
                                          width: AppDimensions.space8),
                                      UiText(
                                        context.uiCopy('Delete chat'),
                                        style: AppTypography.body.copyWith(
                                          color: AppColors.softCoral,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              onSelected: (_) => onDelete?.call(),
                            ),
                          )
                        else
                          const SizedBox(height: 22),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Empty State
class _ChatEmptyState extends StatelessWidget {
  const _ChatEmptyState(
      {required this.hasSearchQuery, required this.onViewInterests});
  final VoidCallback? onViewInterests;

  final bool hasSearchQuery;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SilarahEmptyState(
      visual: SilarahEmptyVisual.conversations,
      ctaLabel: 'View interests',
      onCta: onViewInterests,
      title: hasSearchQuery
          ? l10n.chat_noConversationsFound
          : l10n.chat_noConversationsYet,
      subtitle: hasSearchQuery
          ? l10n.chat_noConversationsFoundBody
          : l10n.chat_noConversationsYetBody,
    );
  }
}
