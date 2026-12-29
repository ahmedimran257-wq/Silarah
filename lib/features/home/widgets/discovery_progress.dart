import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:silarah/l10n/ui_copy.dart';
import 'package:silarah/l10n/browse_copy.dart';
import '../../../core/cubits/discovery/discovery_feed_state.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';

/// One exposure per visible row. Prefetched rows must never count as seen.
class DiscoveryExposure extends StatefulWidget {
  const DiscoveryExposure(
      {super.key,
      required this.profileId,
      required this.onSeen,
      required this.child});
  final String? profileId;
  final Future<bool> Function(String) onSeen;
  final Widget child;
  @override
  State<DiscoveryExposure> createState() => _DiscoveryExposureState();
}

class _DiscoveryExposureState extends State<DiscoveryExposure>
    with WidgetsBindingObserver {
  Timer? _timer;
  String? _completed;
  bool _active = true;
  bool _scrolling = false;
  ScrollPosition? _position;

  void _scrollChanged() {
    _scrolling = _position?.isScrollingNotifier.value ?? false;
    _schedule();
  }

  void _offsetChanged() {
    // jumpTo and layout corrections can change the viewport without starting
    // a drag. During a real drag we wait for isScrollingNotifier to settle.
    if (!_scrolling) _schedule();
  }

  bool _inView() {
    final child = context.findRenderObject();
    if (child is! RenderBox || !child.attached || !child.hasSize) return false;
    final viewport = RenderAbstractViewport.maybeOf(child);
    if (viewport is! RenderBox) return _position == null;
    final box = viewport as RenderBox;
    if (!box.hasSize || child.size.isEmpty || box.size.isEmpty) return false;
    final origin = child.localToGlobal(Offset.zero, ancestor: box);
    final intersection =
        (origin & child.size).intersect(Offset.zero & box.size);
    final target = child.size.height.clamp(0.0, box.size.height);
    return !intersection.isEmpty && intersection.height >= target * .70;
  }

  bool _visible = false;
  int _epoch = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _active =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
            AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (!identical(_position, next)) {
      _position?.removeListener(_offsetChanged);
      _position?.isScrollingNotifier.removeListener(_scrollChanged);
      _position = next;
      _position?.addListener(_offsetChanged);
      _position?.isScrollingNotifier.addListener(_scrollChanged);
      _scrolling = _position?.isScrollingNotifier.value ?? false;
    }
    _visible = TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    _schedule();
  }

  @override
  void didUpdateWidget(DiscoveryExposure oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profileId != widget.profileId) {
      _completed = null;
      _schedule();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _schedule();
  }

  void _schedule({bool retry = false}) {
    _timer?.cancel();
    final epoch = ++_epoch;
    final id = widget.profileId;
    if (!_active || !_visible || _scrolling || id == null || _completed == id) {
      return;
    }
    // The clock starts on settle/resume, even when no new frame is due.
    // Check again at expiry in case layout has changed without a scroll.
    if (_position != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && epoch == _epoch && !_inView()) _timer?.cancel();
      });
    }
    _timer = Timer(Duration(seconds: retry ? 5 : 2), () async {
      if (!mounted || epoch != _epoch) return;
      if (!_inView()) return;
      final ok = await widget.onSeen(id);
      if (!mounted || epoch != _epoch) return;
      if (ok) {
        _completed = id;
      } else if (!retry) {
        _schedule(retry: true);
      }
    });
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.depth == 0 &&
                n.metrics.axis == Axis.horizontal &&
                (n is ScrollStartNotification || n is ScrollEndNotification)) {
              _scrolling = n is ScrollStartNotification;
              _schedule();
            }
            return false;
          },
          child: widget.child);
  @override
  void dispose() {
    _position?.removeListener(_offsetChanged);
    _position?.isScrollingNotifier.removeListener(_scrollChanged);
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }
}

class DiscoveryFinish extends StatelessWidget {
  const DiscoveryFinish(
      {super.key,
      required this.lane,
      required this.onSwitch,
      required this.onAdjust});
  final DiscoveryLane lane;
  final ValueChanged<DiscoveryLane> onSwitch;
  final VoidCallback onAdjust;
  @override
  Widget build(BuildContext context) {
    return Center(
        child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.filter_alt_outlined,
                  size: 44, color: AppColors.champagneGold),
              const SizedBox(height: 18),
              UiText.verbatim(BrowseText.empty(context),
                  style: AppTypography.screenTitle,
                  textAlign: TextAlign.center),
              const SizedBox(height: 10),
              UiText.verbatim(BrowseText.noResults(context),
                  style: AppTypography.bodyMuted, textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton(
                  onPressed: () => onSwitch(DiscoveryLane.fresh),
                  child: UiText.verbatim(BrowseText.fresh(context),
                      textAlign: TextAlign.center)),
              TextButton(
                  onPressed: onAdjust,
                  child: UiText.verbatim(BrowseText.adjust(context),
                      textAlign: TextAlign.center)),
            ])));
  }
}

class DiscoveryOptions extends StatelessWidget {
  const DiscoveryOptions(
      {super.key, required this.lane, required this.onSwitch, this.onHide});
  final DiscoveryLane lane;
  final ValueChanged<DiscoveryLane> onSwitch;
  final VoidCallback? onHide;
  @override
  Widget build(BuildContext context) {
    final hidden = lane == DiscoveryLane.passed;
    return PopupMenuButton<BrowseText>(
        tooltip: BrowseText.options(context),
        icon: const Icon(Icons.more_vert_rounded),
        onSelected: (option) {
          switch (option) {
            case BrowseText.pass || BrowseText.restore:
              onHide?.call();
            case BrowseText.revisit:
              onSwitch(DiscoveryLane.revisit);
            case BrowseText.hidden:
              onSwitch(DiscoveryLane.passed);
            case BrowseText.fresh:
              onSwitch(DiscoveryLane.fresh);
            default:
              break;
          }
        },
        itemBuilder: (context) => [
              for (final option in [
                if (lane != DiscoveryLane.fresh)
                  (BrowseText.fresh, Icons.auto_awesome_outlined),
                if (lane != DiscoveryLane.revisit)
                  (BrowseText.revisit, Icons.history),
                if (!hidden) (BrowseText.hidden, Icons.visibility_off_outlined),
                if (onHide != null)
                  (
                    hidden ? BrowseText.restore : BrowseText.pass,
                    hidden ? Icons.undo : Icons.remove_circle_outline
                  ),
              ])
                PopupMenuItem(
                    value: option.$1,
                    child: Row(children: [
                      Icon(option.$2, size: 20),
                      const SizedBox(width: 12),
                      Expanded(child: UiText.verbatim(option.$1(context))),
                    ]))
            ]);
  }
}
