import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/legal/public_site_links.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../l10n/play_update_copy.dart';
import '../../../l10n/ui_copy.dart';

export '../../../l10n/play_update_copy.dart' show UpdateText;

abstract final class PlayUpdates {
  static const channel = MethodChannel('com.silarah.app/platform_actions');
  static const _deferredKey = 'play_update_deferred';
  static bool _opening = false;

  // Null means the store could not confirm eligibility. Never advertise
  // an update from a hardcoded version, a website or a different account.
  static Future<int?> check({bool manual = false}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final code = await channel
          .invokeMethod<int>('availablePlayUpdate')
          .timeout(const Duration(seconds: 8));
      if (code == null || code < 0) return null;
      if (manual || code == 0) return code;
      final value =
          (await SharedPreferences.getInstance()).getString(_deferredKey);
      final parts = value?.split('/');
      if (parts != null && parts.length == 2 && parts.first == '$code') {
        final left = (int.tryParse(parts.last) ?? 0) -
            DateTime.now().millisecondsSinceEpoch;
        if (left > 0 && left <= const Duration(days: 1).inMilliseconds) {
          return null;
        }
      }
      return code;
    } catch (_) {
      return null;
    }
  }

  static Future<void> defer(int code) async {
    try {
      final until =
          DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch;
      await (await SharedPreferences.getInstance())
          .setString(_deferredKey, '$code/$until');
    } catch (_) {
      // Dismiss for this visit even if local storage is unavailable.
    }
  }

  static Future<void> open(BuildContext context, {int? version}) async {
    if (_opening) return;
    _opening = true;
    try {
      final code = version ?? await check(manual: true);
      if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      if (code == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: UiText.verbatim(UpdateText.current(context))));
        return;
      }
      if (code != null) {
        try {
          final opened = await channel
              .invokeMethod<bool>('openPlayUpdate', {'version': code});
          if (opened == true) {
            await defer(code);
            return;
          }
        } catch (_) {
          // The listing also works on devices that cannot use the in-app flow.
        }
      }
      for (final uri in [
        PublicSiteLinks.googlePlayAppListing,
        PublicSiteLinks.googlePlayWebListing
      ]) {
        if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
          return;
        }
        try {
          if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
            return;
          }
        } catch (_) {
          // Try the HTTPS listing if the Play app isn't available.
        }
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: UiText.verbatim(
                context.uiCopy('Google Play could not be opened.'))));
      }
    } finally {
      _opening = false;
    }
  }
}

/// Non-modal. Calls, consent and navigation always take priority.
class PlayUpdateBanner extends StatefulWidget {
  const PlayUpdateBanner({super.key, this.visible = true});
  final bool visible;

  @override
  State<PlayUpdateBanner> createState() => _PlayUpdateBannerState();
}

class _PlayUpdateBannerState extends State<PlayUpdateBanner>
    with WidgetsBindingObserver {
  int? _code;
  DateTime? _checked;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (_busy ||
        (_checked != null &&
            DateTime.now().difference(_checked!) <
                const Duration(minutes: 30))) {
      return;
    }
    _busy = true;
    final code = await PlayUpdates.check();
    _busy = false;
    _checked = DateTime.now();
    if (mounted) setState(() => _code = code);
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    if (!widget.visible || code == null || code <= 0) {
      return const SizedBox.shrink();
    }
    return Material(
      color: AppColors.goldGlow,
      child: Row(children: [
        const SizedBox(width: 12),
        Expanded(
            child: UiText.verbatim(UpdateText.available(context),
                style: AppTypography.caption
                    .copyWith(color: AppColors.pearlWhite))),
        Flexible(
            child: TextButton(
          onPressed: () async {
            setState(() => _code = null);
            await PlayUpdates.open(context, version: code);
          },
          child: UiText.verbatim(UpdateText.update(context),
              style: TextStyle(color: AppColors.champagneGold)),
        )),
        IconButton(
          tooltip: UpdateText.later(context),
          icon: Icon(Icons.close_rounded, size: 19, color: AppColors.slateMist),
          onPressed: () {
            setState(() => _code = null);
            unawaited(PlayUpdates.defer(code));
          },
        ),
      ]),
    );
  }
}
