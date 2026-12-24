import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/legal/public_site_links.dart';
import '../../../core/services/connectivity_service.dart';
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
      return await _deferred(code) ? null : code;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> _deferred(int code) async {
    try {
      final value =
          (await SharedPreferences.getInstance()).getString(_deferredKey);
      final parts = value?.split('/');
      if (parts != null && parts.length == 2 && parts.first == '$code') {
        final left = (int.tryParse(parts.last) ?? 0) -
            DateTime.now().millisecondsSinceEpoch;
        if (left > 0 && left <= const Duration(days: 1).inMilliseconds) {
          return true;
        }
      }
    } catch (_) {
      // A preference read failure must not hide a confirmed Play offer.
    }
    return false;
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

  static Future<bool> open(BuildContext context, {int? version}) async {
    if (_opening) return false;
    _opening = true;
    try {
      final code = version ?? await check(manual: true);
      if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
        return false;
      }
      if (code == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: UiText.verbatim(UpdateText.current(context))));
        return false;
      }
      if (code != null) {
        try {
          final opened = await channel
              .invokeMethod<bool>('openPlayUpdate', {'version': code});
          if (opened == true) return true;
          if (opened == null) return false; // User cancelled the Play UI.
        } catch (_) {
          // The listing also works on devices that cannot use the in-app flow.
        }
      }
      for (final uri in [
        PublicSiteLinks.googlePlayAppListing,
        PublicSiteLinks.googlePlayWebListing
      ]) {
        if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
          return false;
        }
        try {
          if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
            return true;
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
      return false;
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
  Timer? _refreshTimer;
  StreamSubscription<bool>? _network;
  bool _busy = false;
  bool _launching = false;
  int _failures = 0;
  int _generation = 0;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (ConnectivityService.isInitialized) {
      _network = ConnectivityService.instance.connectivityStream
          .distinct()
          .listen((online) {
        if (online && _failures > 0) unawaited(_refresh());
      });
    }
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(PlayUpdateBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    if (widget.visible) {
      unawaited(_refresh());
    } else {
      _refreshTimer?.cancel();
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    unawaited(_network?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _refreshTimer?.cancel();
    } else {
      unawaited(_refresh());
    }
  }

  void _schedule() {
    _refreshTimer?.cancel();
    if (!mounted || !_foreground || !widget.visible) return;
    final delay = switch (_failures) {
      1 => const Duration(seconds: 12),
      2 => const Duration(minutes: 1),
      _ => const Duration(minutes: 15),
    };
    _refreshTimer = Timer(delay, _refresh);
  }

  Future<void> _refresh() async {
    if (!mounted ||
        _busy ||
        _launching ||
        !_foreground ||
        !widget.visible ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    _busy = true;
    final generation = _generation;
    // Separate unknown eligibility from explicit dismissal and "up to date".
    final code = await PlayUpdates.check(manual: true);
    final deferred =
        code != null && code > 0 && await PlayUpdates._deferred(code);
    _busy = false;
    if (!mounted || generation != _generation) return;
    if (code == null) {
      // Temporary store failures should not erase a previously verified offer.
      _failures++;
    } else {
      _failures = 0;
      setState(() => _code = deferred ? null : code);
    }
    _schedule();
  }

  Future<void> _open(int code) async {
    if (_launching) return;
    _generation++;
    setState(() => _launching = true);
    final opened = await PlayUpdates.open(context, version: code);
    if (!mounted) return;
    setState(() {
      _launching = false;
      if (opened) _code = null;
    });
    _schedule();
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    if (!widget.visible ||
        code == null ||
        code <= 0 ||
        MediaQuery.viewInsetsOf(context).bottom > 0) {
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
          onPressed: _launching ? null : () => _open(code),
          child: UiText.verbatim(UpdateText.update(context),
              style: TextStyle(color: AppColors.champagneGold)),
        )),
        IconButton(
          tooltip: UpdateText.later(context),
          icon: Icon(Icons.close_rounded, size: 19, color: AppColors.slateMist),
          onPressed: _launching
              ? null
              : () {
                  _generation++;
                  setState(() => _code = null);
                  _schedule();
                  unawaited(PlayUpdates.defer(code));
                },
        ),
      ]),
    );
  }
}
