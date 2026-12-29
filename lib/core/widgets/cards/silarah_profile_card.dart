import 'package:silarah/l10n/ui_copy.dart';
import 'package:flutter/material.dart';
import '../../theme/app_colors.dart';
import '../../../l10n/discover_layout_copy.dart';

import '../../theme/app_typography.dart';
import '../buttons/silarah_pressable.dart';
import '../loaders/silarah_blur_image.dart';
import '../loaders/silarah_shimmer.dart';

class SilarahProfileCard extends StatelessWidget {
  const SilarahProfileCard({
    super.key,
    required this.displayName,
    required this.age,
    required this.cityName,
    this.sect,
    this.deenLevel,
    this.profession,
    this.photoUrl,
    this.photoCount = 0,
    this.isPhotoPrivate = false,
    this.isVerified = false,
    this.isGuardianManaged = false,
    this.onTap,
    this.onSendInterest,
    this.onBookmark,
    this.onHide,
    this.hideLabel,
    this.saving = false,
    this.opening = false,
    this.isBookmarked = false,
    this.interestActionLabel = 'Send Interest',
    this.isInterestActionEnabled = true,
    this.lastActiveLabel,
    this.previousMatchLabel,
    this.blurhash,
    this.photoHeroTag,
  });

  final String displayName;
  final int age;
  final String cityName;
  final String? sect;
  final String? deenLevel;
  final String? profession; // blueprint: shown on card below location
  final String? photoUrl;
  final int photoCount;
  final bool isPhotoPrivate;
  final bool isVerified;
  final bool isGuardianManaged;
  final VoidCallback? onTap;
  final VoidCallback? onSendInterest;
  final VoidCallback? onBookmark;
  final VoidCallback? onHide;
  final String? hideLabel;
  final bool saving;
  final bool opening;
  final bool isBookmarked;
  final String interestActionLabel;
  final bool isInterestActionEnabled;
  final String? lastActiveLabel;
  final String? previousMatchLabel;
  final String? blurhash;
  final Object? photoHeroTag;

  @override
  Widget build(BuildContext context) {
    final muted = AppColors.slateMist;
    final accent = AppColors.champagneGold;
    final fast = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final portrait = _ProfileCardPhoto(
        photoUrl: photoUrl, blurhash: blurhash, isPhotoPrivate: isPhotoPrivate);
    final faith = [
      if (sect?.trim().isNotEmpty == true) context.uiCopy(_formatSect(sect!)),
      if (deenLevel?.trim().isNotEmpty == true)
        context.uiCopy(_formatDeen(deenLevel!)),
    ].join(' · ');
    final label = lastActiveLabel ?? '';
    final online = label == context.uiCopy('Online now');
    final title = '$displayName, $age';
    Widget fact(IconData icon, String text, {Color? color}) => Padding(
        padding: const EdgeInsets.only(top: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(icon, size: 16, color: color ?? muted)),
          const SizedBox(width: 6),
          Expanded(
              child: UiText.verbatim(text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.body.copyWith(
                      fontSize: 14,
                      height: 1.35,
                      color: color ?? AppColors.pearlWhite)))
        ]));
    return Container(
        key: const Key('discovery_profile_card_frame'),
        decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            border: Border.all(color: AppColors.cardBorder),
            borderRadius: BorderRadius.circular(18)),
        clipBehavior: Clip.antiAlias,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Stack(children: [
            SilarahPressable(
              onTap: onTap,
              pressedScale: .99,
              child: Padding(
                  padding: const EdgeInsets.all(13),
                  child: LayoutBuilder(builder: (context, c) {
                    final w = (c.maxWidth * .36).clamp(86.0, 140.0);
                    return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                              width: w,
                              height: w * 1.21,
                              child: ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: Stack(fit: StackFit.expand, children: [
                                    if (photoHeroTag == null)
                                      portrait
                                    else
                                      Hero(tag: photoHeroTag!, child: portrait),
                                    if (photoCount > 1 && !isPhotoPrivate)
                                      PositionedDirectional(
                                          bottom: 7,
                                          start: 7,
                                          child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                  color:
                                                      AppColors.overlayBlack55,
                                                  borderRadius:
                                                      BorderRadius.circular(7)),
                                              child: Padding(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 6,
                                                      vertical: 3),
                                                  child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        const Icon(
                                                            Icons
                                                                .collections_outlined,
                                                            size: 14,
                                                            color:
                                                                Colors.white),
                                                        const SizedBox(
                                                            width: 4),
                                                        UiText.verbatim(
                                                            '$photoCount',
                                                            style: AppTypography
                                                                .caption
                                                                .copyWith(
                                                                    color: Colors
                                                                        .white))
                                                      ])))),
                                  ]))),
                          const SizedBox(width: 13),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                        end: 34, top: 3, bottom: 3),
                                    child: Row(children: [
                                      Flexible(
                                          child: UiText.verbatim(title,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: AppTypography.bodyMedium
                                                  .copyWith(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      fontSize: 19,
                                                      height: 1.22))),
                                      if (isVerified) const SizedBox(width: 5),
                                      if (isVerified)
                                        Semantics(
                                            container: true,
                                            excludeSemantics: true,
                                            label: context.uiCopy(
                                                'Profile photo verified'),
                                            child: Icon(Icons.verified_outlined,
                                                color: AppColors.verifiedTeal,
                                                size: 17)),
                                    ])),
                                if (cityName.trim().isNotEmpty)
                                  fact(Icons.location_on_outlined, cityName),
                                if (profession?.trim().isNotEmpty == true)
                                  fact(Icons.work_outline_rounded, profession!),
                                if (faith.isNotEmpty)
                                  Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: UiText.verbatim(faith,
                                          style: AppTypography.caption.copyWith(
                                              fontSize: 14, color: muted))),
                                if (isPhotoPrivate)
                                  fact(
                                      Icons.lock_outline_rounded,
                                      DiscoverLayoutCopy.of(context)
                                          .privatePhoto),
                                if (isGuardianManaged || label.isNotEmpty)
                                  Padding(
                                      padding: const EdgeInsets.only(top: 7),
                                      child: Wrap(
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          spacing: 7,
                                          runSpacing: 4,
                                          children: [
                                            if (isGuardianManaged)
                                              Semantics(
                                                  container: true,
                                                  excludeSemantics: true,
                                                  label: context.uiCopy(
                                                      'Guardian-managed profile'),
                                                  child: Icon(
                                                      Icons
                                                          .family_restroom_rounded,
                                                      color: accent,
                                                      size: 17)),
                                            if (label.isNotEmpty)
                                              UiText.verbatim(label,
                                                  style: AppTypography.caption
                                                      .copyWith(
                                                          color: online
                                                              ? accent
                                                              : muted)),
                                          ])),
                                if (previousMatchLabel != null)
                                  fact(Icons.history_rounded,
                                      previousMatchLabel!,
                                      color: muted),
                              ]))
                        ]);
                  })),
            ),
            PositionedDirectional(
                end: 2,
                top: 2,
                child: Semantics(
                    toggled: isBookmarked,
                    child: SilarahPressable(
                        onTap: saving ? null : onBookmark,
                        haptic: false,
                        pressedScale: .88,
                        semanticLabel: isBookmarked
                            ? 'Remove saved profile'
                            : 'Save profile',
                        child: SizedBox.square(
                            dimension: 48,
                            child: Center(
                                child: AnimatedSwitcher(
                                    duration: fast,
                                    switchInCurve: Curves.easeOutCubic,
                                    transitionBuilder: _actionTransition,
                                    child: saving
                                        ? SilarahActivityIndicator(
                                            size: 17, color: accent)
                                        : Icon(
                                            isBookmarked
                                                ? Icons.bookmark_rounded
                                                : Icons
                                                    .bookmark_outline_rounded,
                                            key: ValueKey(isBookmarked),
                                            color: isBookmarked
                                                ? accent
                                                : AppColors.pearlWhite,
                                            size: 24))))))),
            if (onHide != null && hideLabel != null)
              PositionedDirectional(
                  start: 12,
                  top: 12,
                  child: PopupMenuButton<bool>(
                      tooltip:
                          MaterialLocalizations.of(context).showMenuTooltip,
                      icon: const DecoratedBox(
                          decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.overlayBlack55),
                          child: Padding(
                              padding: EdgeInsets.all(5),
                              child: Icon(Icons.more_horiz_rounded,
                                  color: Colors.white, size: 20))),
                      onSelected: (_) => onHide?.call(),
                      itemBuilder: (_) => [
                            PopupMenuItem(
                                value: true, child: UiText.verbatim(hideLabel!))
                          ])),
          ]),
          Divider(
              height: 1, indent: 13, endIndent: 13, color: AppColors.divider),
          Padding(
              padding: const EdgeInsets.all(9),
              child: Row(children: [
                Expanded(
                    flex: 9,
                    child: SilarahPressable(
                        onTap: onTap,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Center(
                                child: AnimatedSwitcher(
                                    duration: fast,
                                    child: opening
                                        ? SilarahActivityIndicator(
                                            size: 18, color: accent)
                                        : UiText('View profile',
                                            textAlign: TextAlign.center,
                                            style: AppTypography.bodyMedium
                                                .copyWith(
                                                    fontWeight: FontWeight.w600,
                                                    color: accent))))))),
                const SizedBox(width: 8),
                Expanded(
                    flex: 11,
                    child: _SendInterestButton(
                        label: interestActionLabel,
                        enabled: isInterestActionEnabled,
                        onTap: onSendInterest)),
              ]))
        ]));
  }

  // Stored sects can be upper-case enum names; chips read in title case.
  String _formatSect(String raw) {
    if (raw != raw.toUpperCase()) return raw;
    return raw.toLowerCase().replaceAllMapped(
          RegExp(r'(^|[\s/(-])([a-z])'),
          (m) => '${m[1]}${m[2]!.toUpperCase()}',
        );
  }

  String _formatDeen(String raw) {
    switch (raw) {
      case 'practicing':
        return 'Practicing';
      case 'moderate':
        return 'Moderate';
      case 'cultural':
        return 'Cultural';
      default:
        return raw;
    }
  }
}

class _ProfileCardPhoto extends StatelessWidget {
  const _ProfileCardPhoto({
    required this.photoUrl,
    required this.blurhash,
    required this.isPhotoPrivate,
  });

  final String? photoUrl;
  final String? blurhash;
  final bool isPhotoPrivate;

  @override
  Widget build(BuildContext context) {
    if (photoUrl != null && !isPhotoPrivate) {
      return _PhotoLayer(url: photoUrl!, blurhash: blurhash);
    }
    return _PrivatePhotoPlaceholder(
      isPrivate: isPhotoPrivate,
    );
  }
}

// Sub-widgets
class _PhotoLayer extends StatelessWidget {
  const _PhotoLayer({required this.url, this.blurhash});
  final String url;
  final String? blurhash;

  @override
  Widget build(BuildContext context) {
    return SilarahBlurImage(
      imageUrl: url,
      blurhash: blurhash,
      fit: BoxFit.cover,
    );
  }
}

class _PrivatePhotoPlaceholder extends StatelessWidget {
  const _PrivatePhotoPlaceholder({required this.isPrivate});
  final bool isPrivate;
  @override
  Widget build(BuildContext context) {
    // Never render the protected URL, even as a blurred background.
    return DecoratedBox(
        decoration: BoxDecoration(
            gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
              AppColors.surfaceGlassHover,
              AppColors.champagneGold.withValues(alpha: .12)
            ])),
        child: Center(
            child: Icon(
                isPrivate
                    ? Icons.shield_outlined
                    : Icons.person_outline_rounded,
                size: 32,
                color: AppColors.slateMist)));
  }
}

Widget _actionTransition(Widget child, Animation<double> animation) =>
    FadeTransition(
        opacity: animation,
        child: ScaleTransition(
            scale: animation.drive(Tween(begin: .91, end: 1.0)), child: child));

class _SendInterestButton extends StatelessWidget {
  const _SendInterestButton(
      {required this.label, required this.enabled, this.onTap});
  final String label;
  final bool enabled;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final sending = label == 'Sending...';
    final done = label == 'Interest Sent';
    final active = enabled && onTap != null;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 190);
    final bg = active ? AppColors.champagneGold : AppColors.surfaceGlassHover;
    final fg = active ? AppColors.readableOn(bg) : AppColors.pearlWhite;
    return SilarahPressable(
        onTap: active ? onTap : null,
        pressedScale: .97,
        child: AnimatedContainer(
            key: const Key('discovery_interest_action'),
            duration: duration,
            curve: Curves.easeOutCubic,
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
            decoration: BoxDecoration(
                color: bg, borderRadius: BorderRadius.circular(11)),
            child: Semantics(
                liveRegion: done || sending,
                child: AnimatedSwitcher(
                    duration: duration,
                    transitionBuilder: _actionTransition,
                    child: Row(
                        key: ValueKey(label),
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (sending || done) ...[
                            if (sending)
                              SilarahActivityIndicator(size: 16, color: fg)
                            else
                              Icon(Icons.check_circle_rounded,
                                  size: 17, color: fg),
                            const SizedBox(width: 5)
                          ],
                          Flexible(
                              child: UiText(label,
                                  textAlign: TextAlign.center,
                                  style: AppTypography.bodyMedium.copyWith(
                                      height: 1.28,
                                      color: fg,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600)))
                        ])))));
  }
}
