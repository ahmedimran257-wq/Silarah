import 'package:silarah/l10n/ui_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/cubits/interests/interests_cubit.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/buttons/silarah_pressable.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/models/interest_note.dart';
import '../../../core/widgets/overlays/silarah_bottom_sheet.dart';
import '../../../l10n/generated/app_localizations.dart';

/// Shows the interest note sheet and returns the note text (or null).
/// If the user presses "Send without note", returns empty string.
/// If the user cancels, returns null.
Future<String?> showInterestNoteSheet(
  BuildContext context, {
  required String firstName,
}) {
  return showSilarahBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _InterestNoteSheet(firstName: firstName),
  );
}

/// Tells the member why their interest was not sent. Reports nothing after a
/// cancelled sheet, a double tap or the daily limit, which has its own sheet.
void showInterestSendFailure(BuildContext context) {
  final failure = context.read<InterestsCubit>().takeSendFailure();
  if (failure == null) return;
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      content: UiText(context.uiCopy(failure.message)),
    ));
}

class _InterestNoteSheet extends StatefulWidget {
  const _InterestNoteSheet({required this.firstName});
  final String firstName;

  @override
  State<_InterestNoteSheet> createState() => _InterestNoteSheetState();
}

class _InterestNoteSheetState extends State<_InterestNoteSheet> {
  InterestNote? _choice;
  bool _closing = false;

  void _finish(String value) {
    if (_closing) return;
    _closing = true;
    HapticFeedback.selectionClick();
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final gold = AppColors.champagneGold;
    return SafeArea(
        top: false,
        child: Container(
          margin: const EdgeInsets.all(12),
          constraints: const BoxConstraints(maxWidth: 540),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppDimensions.radiusCard),
            border: Border.all(color: AppColors.cardBorder),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: SilarahSheetHandle()),
                const SizedBox(height: 10),
                Flexible(
                    child: SingleChildScrollView(
                  key: const ValueKey('note-choices'),
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        UiText(
                            context.uiCopyWith('Send interest to {name}',
                                {'name': widget.firstName}),
                            style: AppTypography.bodyMedium.copyWith(
                                color: AppColors.pearlWhite,
                                fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        UiText.verbatim(strings.interestNotePrompt,
                            style: AppTypography.caption),
                        const SizedBox(height: 14),
                        for (final option in InterestNote.values)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _option(option, strings)),
                      ]),
                )),
                Divider(height: 14, color: AppColors.cardBorder),
                FilledButton(
                    key: const ValueKey('confirm-note'),
                    onPressed:
                        _choice == null ? null : () => _finish(_choice!.wire),
                    style: FilledButton.styleFrom(
                        foregroundColor: AppColors.readableOn(gold),
                        backgroundColor: gold,
                        minimumSize: const Size(0, 50),
                        padding: const EdgeInsets.symmetric(
                            vertical: 14, horizontal: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                                AppDimensions.radiusButton))),
                    child: UiText(context.uiCopy('Send with Note'),
                        textAlign: TextAlign.center)),
                TextButton(
                    key: const ValueKey('skip-note'),
                    onPressed: () => _finish(''),
                    style: TextButton.styleFrom(
                        foregroundColor: AppColors.pearlWhite,
                        minimumSize: const Size(0, 48)),
                    child: UiText(context.uiCopy('Send without note'),
                        textAlign: TextAlign.center)),
              ]),
        ));
  }

  Widget _option(InterestNote option, AppLocalizations strings) {
    final selected = _choice == option;
    final gold = AppColors.champagneGold;
    final radius = BorderRadius.circular(AppDimensions.radiusButton);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppDimensions.durationTransition;
    return Semantics(
      checked: selected,
      inMutuallyExclusiveGroup: true,
      child: SilarahPressable(
        key: ValueKey(option),
        pressedScale: .985,
        haptic: false,
        onTap: () {
          if (_closing || selected) return;
          HapticFeedback.selectionClick();
          setState(() => _choice = option);
        },
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          constraints: const BoxConstraints(minHeight: 52),
          decoration: BoxDecoration(
              color: selected
                  ? gold.withValues(alpha: .09)
                  : AppColors.surfaceGlass,
              borderRadius: radius,
              border:
                  Border.all(color: selected ? gold : AppColors.cardBorder)),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(children: [
            AnimatedSwitcher(
                duration: duration,
                transitionBuilder: (child, animation) => ScaleTransition(
                    scale: Tween<double>(begin: .8, end: 1).animate(animation),
                    child: FadeTransition(opacity: animation, child: child)),
                child: Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    key: ValueKey(selected),
                    size: 21,
                    color: selected ? gold : AppColors.slateMist)),
            const SizedBox(width: 12),
            Expanded(
                child: UiText.verbatim(option.label(strings),
                    style: AppTypography.bodyMedium
                        .copyWith(height: 1.35, color: AppColors.pearlWhite))),
          ]),
        ),
      ),
    );
  }
}
