import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:silarah/l10n/ui_copy.dart';
import '../../theme/app_curves.dart';
import '../../theme/app_dimensions.dart';

class SilarahPressable extends StatefulWidget {
  const SilarahPressable({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.enabled = true,
    this.haptic = true,
    this.pressedScale = 0.985,
    this.semanticLabel,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool enabled;
  final bool haptic;
  final double pressedScale;
  final String? semanticLabel;

  @override
  State<SilarahPressable> createState() => _SilarahPressableState();
}

class _SilarahPressableState extends State<SilarahPressable> {
  bool get _interactive =>
      widget.enabled && (widget.onTap != null || widget.onLongPress != null);

  @override
  void didUpdateWidget(covariant SilarahPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_interactive) _pressed = false;
  }

  bool _pressed = false;
  bool _hovered = false;

  void _handleTapDown(TapDownDetails _) {
    if (!_interactive) return;
    setState(() => _pressed = true);
  }

  void _handleTapUp(TapUpDetails _) {
    if (!_interactive) return;
    setState(() => _pressed = false);
  }

  void _handleTapCancel() {
    if (!_interactive) return;
    setState(() => _pressed = false);
  }

  void _handleTap() {
    if (!_interactive) return;
    if (widget.haptic) HapticFeedback.selectionClick();
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    return Semantics(
      button: true,
      enabled: _interactive,
      label: widget.semanticLabel == null
          ? null
          : context.uiCopy(widget.semanticLabel!),
      child: MouseRegion(
        cursor:
            _interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTapDown: _interactive ? _handleTapDown : null,
          onTapUp: _interactive ? _handleTapUp : null,
          onTapCancel: _interactive ? _handleTapCancel : null,
          onTap: _interactive && widget.onTap != null ? _handleTap : null,
          onLongPress: _interactive ? widget.onLongPress : null,
          behavior: HitTestBehavior.opaque,
          child: AnimatedScale(
            scale: _pressed && !reduceMotion ? widget.pressedScale : 1,
            duration: reduceMotion
                ? Duration.zero
                : _pressed
                    ? AppDimensions.durationButtonPress
                    : AppDimensions.durationTransition,
            curve: _pressed ? AppCurves.buttonPress : AppCurves.reveal,
            child: AnimatedSlide(
              duration: reduceMotion
                  ? Duration.zero
                  : AppDimensions.durationTransition,
              curve: AppCurves.reveal,
              offset: Offset(
                  0, !reduceMotion && _hovered && _interactive ? -0.015 : 0),
              child: AnimatedOpacity(
                duration: reduceMotion
                    ? Duration.zero
                    : AppDimensions.durationButtonPress,
                opacity: !widget.enabled ? 0.5 : (_pressed ? 0.9 : 1),
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
