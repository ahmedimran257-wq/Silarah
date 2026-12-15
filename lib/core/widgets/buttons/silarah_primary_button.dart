// The minimum height stays consistent. Large translations can grow vertically.
import 'package:silarah/l10n/ui_copy.dart';
import 'package:flutter/material.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_dimensions.dart';
import '../../theme/app_typography.dart';
import '../loaders/silarah_shimmer.dart';
import 'silarah_pressable.dart';

class SilarahPrimaryButton extends StatelessWidget {
  const SilarahPrimaryButton({
    super.key,
    required this.label,
    required this.onTap,
    this.isLoading = false,
    this.enabled = true,
    this.icon,
    this.width,
    this.haptic = true,
  });

  final String label;
  final VoidCallback? onTap;
  final bool isLoading;
  final bool enabled;
  final IconData? icon;
  final double? width;
  final bool haptic;

  @override
  Widget build(BuildContext context) {
    final isActive = enabled && onTap != null && !isLoading;

    return SilarahPressable(
      onTap: isActive ? onTap : null,
      enabled: isActive,
      haptic: haptic,
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        width: width ?? double.infinity,
        constraints:
            const BoxConstraints(minHeight: AppDimensions.buttonHeight),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isActive
                ? [
                    AppColors.champagneLight,
                    AppColors.champagneGold,
                    AppColors.antiqueGold,
                  ]
                : [
                    AppColors.champagneGold.withValues(alpha: 0.46),
                    AppColors.antiqueGold.withValues(alpha: 0.38),
                  ],
          ),
          border: Border.all(
            color: isActive
                ? AppColors.champagneLight.withValues(alpha: 0.62)
                : AppColors.goldBorder.withValues(alpha: 0.28),
          ),
          boxShadow: isActive
              ? [
                  BoxShadow(
                    color: AppColors.champagneGold.withValues(alpha: 0.18),
                    blurRadius: 22,
                    offset: const Offset(0, 12),
                  ),
                  BoxShadow(
                    color: AppColors.antiqueGold.withValues(alpha: 0.13),
                    blurRadius: 26,
                    offset: const Offset(0, 12),
                  ),
                ]
              : null,
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned(
              left: 1,
              right: 1,
              top: 1,
              height: 20,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(AppDimensions.radiusButton - 1),
                  ),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.white.withValues(alpha: isActive ? 0.22 : 0.08),
                      Colors.white.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
            Center(
              heightFactor: 1,
              child: isLoading
                  ? SilarahPulseLoader(
                      size: 26,
                      accentColor: AppColors.obsidianNight,
                      highlightColor: AppColors.obsidianDeep,
                      markColor: AppColors.champagneLight,
                      coreGradientColors: [
                        AppColors.obsidianNight,
                        AppColors.obsidianDeep,
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (icon != null) ...[
                            Icon(
                              icon,
                              color: AppColors.obsidianNight,
                              size: AppDimensions.iconSizeMedium,
                            ),
                            const SizedBox(width: AppDimensions.space8),
                          ],
                          Flexible(
                            child: UiText(
                              label,
                              textAlign: TextAlign.center,
                              style: AppTypography.button.copyWith(
                                color: AppColors.obsidianNight,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
