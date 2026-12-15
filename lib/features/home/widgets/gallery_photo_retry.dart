import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../l10n/ui_copy.dart';

/// A 429 pauses the button in both viewers. Expiry only restores the
/// action. It never makes a request on the member's behalf.
class GalleryPhotoRetry extends StatefulWidget {
  const GalleryPhotoRetry({
    super.key,
    required this.retryAt,
    required this.onRetry,
    this.fullscreen = false,
  });

  final DateTime retryAt;
  final VoidCallback onRetry;
  final bool fullscreen;

  @override
  State<GalleryPhotoRetry> createState() => _GalleryPhotoRetryState();
}

class _GalleryPhotoRetryState extends State<GalleryPhotoRetry> {
  Timer? _cooldown;

  @override
  void initState() {
    super.initState();
    _scheduleRetry();
  }

  @override
  void didUpdateWidget(GalleryPhotoRetry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.retryAt != oldWidget.retryAt) _scheduleRetry();
  }

  void _scheduleRetry() {
    _cooldown?.cancel();
    _cooldown = null;
    final delay = widget.retryAt.difference(DateTime.now());
    if (delay > Duration.zero) {
      _cooldown = Timer(delay, () => setState(() => _cooldown = null));
    }
  }

  @override
  void dispose() {
    _cooldown?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.fullscreen ? AppColors.onMedia : AppColors.pearlWhite;
    return Center(
      child: _cooldown == null
          ? TextButton.icon(
              onPressed: widget.onRetry,
              style: TextButton.styleFrom(foregroundColor: color),
              icon: const Icon(Icons.refresh_rounded),
              label: const UiText('Reload photo'),
            )
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: UiText.verbatim(
                AppLocalizations.of(context).photoReadTemporarilyLimited,
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(color: color),
              ),
            ),
    );
  }
}
