// SILARAH — Discovery Filter Bar
// Each shortcut opens the matching section of the comprehensive filter sheet.
import 'package:silarah/l10n/ui_copy.dart';
import 'package:flutter/material.dart';
import '../../../l10n/discover_layout_copy.dart';
import '../../../core/widgets/buttons/silarah_pressable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/cubits/discovery/discovery_feed_cubit.dart';
import '../../../core/cubits/discovery/discovery_feed_state.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../l10n/generated/app_localizations.dart';
import 'discovery_filter_sheet.dart';

class DiscoveryFilterBar extends StatelessWidget {
  const DiscoveryFilterBar({super.key, this.onSaved});
  final VoidCallback? onSaved;

  @override
  Widget build(BuildContext context) {
    return BlocSelector<DiscoveryFeedCubit, DiscoveryFeedState,
        DiscoveryFilter>(
      selector: (state) => state.activeFilter,
      builder: (context, f) {
        final l10n = AppLocalizations.of(context);
        final radius = f.effectiveMaxDistanceKm;
        final copy = DiscoverLayoutCopy.of(context);
        return SizedBox(
          height: MediaQuery.textScalerOf(context).scale(14).clamp(14, 40) + 38,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(children: [
              _Chip(
                icon: Icons.place_outlined,
                accentSlot: 2,
                label: f.cityName ??
                    f.stateName ??
                    (radius != null
                        ? context.uiCopyWith('Within {km} km', {'km': radius})
                        : f.isAcrossIndia
                            ? context.uiCopy('Across India')
                            : f.distanceLabel ??
                                l10n.preferences_label_location),
                isActive: !f.isAcrossIndia,
                onTap: () => showDiscoveryFilterSheet(context,
                    initial: f, scrollToSection: 'all_india'),
              ),
              const SizedBox(width: AppDimensions.space8),
              _Chip(
                icon: Icons.tune_rounded,
                accentSlot: 0,
                label: f.activeCount > 0
                    ? l10n.discovery_filters_count(f.activeCount)
                    : copy.filters,
                isActive: f.isActive,
                onTap: () => _showAllFilters(context, f),
              ),
              if (onSaved != null) ...[
                const SizedBox(width: AppDimensions.space8),
                _Chip(
                    icon: Icons.bookmark_outline_rounded,
                    accentSlot: 1,
                    label: copy.saved,
                    isActive: false,
                    onTap: onSaved!),
              ],
              // The full list is in Filters. Surface active criteria for quick edits.
              if (f.ageMin != null || f.ageMax != null) ...[
                const SizedBox(width: AppDimensions.space8),
                _Chip(
                  icon: Icons.cake_outlined,
                  accentSlot: 1,
                  label: '${f.ageMin ?? 18}–${f.ageMax ?? 65}',
                  isActive: f.ageMin != null || f.ageMax != null,
                  onTap: () => _showAgeFilter(context, f),
                ),
              ],
              if (f.sect != null) ...[
                const SizedBox(width: AppDimensions.space8),
                _Chip(
                  icon: Icons.mosque_outlined,
                  accentSlot: 2,
                  label: f.sect != null ? discoveryFacetLabel(f.sect!) : 'Sect',
                  isActive: f.sect != null,
                  onTap: () => _showSectFilter(context, f),
                ),
              ],
              if (f.deenLevel != null) ...[
                const SizedBox(width: AppDimensions.space8),
                _Chip(
                  icon: Icons.brightness_5_outlined,
                  accentSlot: 3,
                  label: f.deenLevel != null
                      ? _formatDeen(f.deenLevel!)
                      : 'Deen Level',
                  isActive: f.deenLevel != null,
                  onTap: () => _showDeenFilter(context, f),
                ),
              ],
              if (f.trustFilter != null) ...[
                const SizedBox(width: AppDimensions.space8),
                _Chip(
                  icon: Icons.verified_user_outlined,
                  accentSlot: 4,
                  label: 'Trust checks',
                  isActive: f.trustFilter != null,
                  onTap: () => _showTrustFilter(context, f),
                ),
              ],
              if (f.familyType != null) ...[
                const SizedBox(width: AppDimensions.space8),
                _Chip(
                  icon: Icons.people_outline_rounded,
                  accentSlot: 5,
                  label: f.familyType != null
                      ? discoveryFacetLabel(f.familyType!)
                      : 'Family Type',
                  isActive: f.familyType != null,
                  onTap: () => _showFamilyFilter(context, f),
                ),
              ],
            ]),
          ),
        );
      },
    );
  }

  // Filter openers
  void _showAllFilters(BuildContext context, DiscoveryFilter filter) {
    showDiscoveryFilterSheet(context, initial: filter);
  }

  void _showAgeFilter(BuildContext context, DiscoveryFilter filter) {
    showDiscoveryFilterSheet(context, initial: filter, scrollToSection: 'age');
  }

  void _showSectFilter(BuildContext context, DiscoveryFilter filter) {
    showDiscoveryFilterSheet(context, initial: filter, scrollToSection: 'sect');
  }

  void _showDeenFilter(BuildContext context, DiscoveryFilter filter) {
    showDiscoveryFilterSheet(context, initial: filter, scrollToSection: 'deen');
  }

  void _showTrustFilter(BuildContext context, DiscoveryFilter filter) {
    showDiscoveryFilterSheet(context,
        initial: filter, scrollToSection: 'verified');
  }

  void _showFamilyFilter(BuildContext context, DiscoveryFilter filter) {
    showDiscoveryFilterSheet(context,
        initial: filter, scrollToSection: 'family');
  }

  static String _formatDeen(String raw) {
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

// Chip widget
class _Chip extends StatelessWidget {
  const _Chip({
    required this.icon,
    required this.accentSlot,
    required this.label,
    required this.isActive,
    required this.onTap,
  });

  final IconData icon;
  final int accentSlot;
  final String label;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.spectrum(accentSlot);
    return SilarahPressable(
      onTap: onTap,
      pressedScale: .96,
      child: Center(
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : AppDimensions.durationTransition,
          constraints: const BoxConstraints(
            minHeight: 46,
            maxWidth: 176,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: 13,
            vertical: AppDimensions.space8,
          ),
          decoration: BoxDecoration(
            color: isActive
                ? accent.withValues(alpha: 0.12)
                : AppColors.surfaceGlass,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isActive
                  ? accent.withValues(alpha: .55)
                  : AppColors.isChromatic
                      ? accent.withValues(alpha: .20)
                      : AppColors.cardBorder,
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                color: isActive
                    ? accent
                    : AppColors.isChromatic
                        ? accent.withValues(alpha: .78)
                        : AppColors.slateMist,
                size: AppDimensions.iconSizeSmall,
              ),
              const SizedBox(width: AppDimensions.space6),
              Flexible(
                child: UiText(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.chipLabel.copyWith(
                    color: isActive ? accent : AppColors.slateMist,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
