// SILARAH — Referral & Ambassador Screen
// Allows users to view their referral code, copy/share it, and track the
// one-time three-day referral Premium reward.
import 'package:silarah/l10n/ui_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/services/referral_service.dart';
import '../../../core/services/platform_action_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/loaders/silarah_shimmer.dart';
import '../../../l10n/generated/app_localizations.dart';

class ReferralScreen extends StatefulWidget {
  const ReferralScreen({super.key});

  @override
  State<ReferralScreen> createState() => _ReferralScreenState();
}

class _ReferralScreenState extends State<ReferralScreen> {
  final _service = ReferralService.instance;
  bool _isLoading = true;
  String _code = 'SILARAH';
  ReferralStats _stats = const ReferralStats(
    totalReferrals: 0,
    rewardsEarned: 0,
    pendingReferrals: 0,
  );

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);

    if (SupabaseService.isInitialized) {
      try {
        final code = await _service.getOrCreateCode();
        final stats = await _service.getStats();
        if (mounted) {
          setState(() {
            _code = code;
            _stats = stats;
            _isLoading = false;
          });
        }
      } catch (e) {
        debugPrint('[ReferralScreen] Error loading referral data: $e');
        if (mounted) setState(() => _isLoading = false);
      }
    } else if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _copyToClipboard() async {
    HapticFeedback.mediumImpact();
    final message = AppLocalizations.of(context).referral_copied;
    await Clipboard.setData(ClipboardData(text: _code));
    _showSnackBar(message);
  }

  Future<void> _shareReferral() async {
    HapticFeedback.mediumImpact();
    if (!SupabaseService.isInitialized) return;
    final l10n = AppLocalizations.of(context);
    final code = await _service.getOrCreateCode();
    await PlatformActionService.instance.shareText(
      text: l10n.referral_shareText(code),
      subject: l10n.referral_shareSubject,
    );
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: UiText(
          message,
          style: AppTypography.body.copyWith(
            color: AppColors.readableOn(AppColors.surfaceGlassHover),
          ),
        ),
        backgroundColor: AppColors.surfaceGlassHover,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
          side: BorderSide(color: AppColors.cardBorder),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: AppColors.obsidianNight,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: l10n.common_button_back,
          icon: Icon(Icons.arrow_back_ios_new_rounded,
              color: AppColors.pearlWhite),
          onPressed: () => Navigator.pop(context),
        ),
        title: UiText(l10n.referral_title,
            style: AppTypography.screenTitle.copyWith(fontSize: 20)),
      ),
      body: _isLoading
          ? Center(child: SilarahPulseLoader(label: l10n.referral_loading))
          : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  UiText.verbatim(l10n.referral_heading,
                      style: AppTypography.screenTitle.copyWith(fontSize: 20),
                      textAlign: TextAlign.start),
                  const SizedBox(height: 8),
                  UiText.verbatim(l10n.referral_body,
                      style: AppTypography.bodyMuted),
                  const SizedBox(height: 20),
                  UiText.verbatim(l10n.referral_codeLabel,
                      style: AppTypography.captionMedium),
                  const SizedBox(height: 6),
                  Material(
                      color: AppColors.surfaceGlass,
                      shape: RoundedRectangleBorder(
                          side: BorderSide(color: AppColors.cardBorder),
                          borderRadius: BorderRadius.circular(12)),
                      child: InkWell(
                          onTap: _copyToClipboard,
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 10),
                              child: Row(children: [
                                Expanded(
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                      UiText.verbatim(_code,
                                          style: AppTypography.bodyMedium
                                              .copyWith(
                                                  fontSize: 18,
                                                  letterSpacing: 1.4)),
                                      UiText.verbatim(l10n.referral_tapToCopy,
                                          style: AppTypography.caption),
                                    ])),
                                Icon(Icons.copy_rounded,
                                    color: AppColors.champagneGold, size: 20),
                              ])))),
                  const SizedBox(height: 16),
                  for (final row in [
                    (l10n.referral_totalInvited, '${_stats.totalReferrals}'),
                    (
                      l10n.referral_rewardsEarned,
                      '${_stats.rewardsEarned} · ${l10n.referral_premiumDays(_stats.premiumDaysEarned)}'
                    ),
                    (l10n.referral_pending, '${_stats.pendingReferrals}')
                  ])
                    Container(
                        decoration: BoxDecoration(
                            border: Border(
                                bottom:
                                    BorderSide(color: AppColors.cardBorder))),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Row(children: [
                          Expanded(
                              child: UiText.verbatim(row.$1,
                                  style: AppTypography.bodyMuted)),
                          const SizedBox(width: 10),
                          Flexible(
                              child: UiText.verbatim(row.$2,
                                  style: AppTypography.bodyMedium,
                                  textAlign: TextAlign.end)),
                        ])),
                  const SizedBox(height: 22),

                  // Share CTA button
                  Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(minHeight: 48),
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.champagneGold,
                        foregroundColor: AppColors.obsidianNight,
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimensions.radiusButton),
                        ),
                        elevation: 0,
                      ),
                      icon: const Icon(Icons.share_rounded, size: 20),
                      label: UiText(l10n.referral_shareButton,
                          style: AppTypography.button),
                      onPressed: _shareReferral,
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
