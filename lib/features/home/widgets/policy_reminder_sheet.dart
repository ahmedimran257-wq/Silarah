import 'package:flutter/material.dart';
import 'package:silarah/l10n/ui_copy.dart';

import '../../../core/legal/legal_documents.dart';
import '../../../core/services/policy_reminder_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/buttons/silarah_primary_button.dart';
import '../../../core/widgets/overlays/silarah_bottom_sheet.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../screens/legal_doc_screen.dart';

class PolicyReminderSheet {
  const PolicyReminderSheet._();

  static Future<void> show(BuildContext context) {
    return showSilarahBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      // A neutral scrim preserves contrast in every visual identity. Using the
      // page background here washed the underlying screen white in light mode.
      barrierColor: Colors.black.withValues(alpha: 0.66),
      builder: (_) => const _PolicyReminderContent(),
    );
  }
}

class _PolicyReminderContent extends StatefulWidget {
  const _PolicyReminderContent();

  @override
  State<_PolicyReminderContent> createState() => _PolicyReminderContentState();
}

class _PolicyReminderContentState extends State<_PolicyReminderContent> {
  bool _saving = false;
  bool _saveFailed = false;

  Future<void> _acknowledge() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    final saved = await PolicyReminderService.instance.acknowledge();
    if (!mounted) return;
    if (saved) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _saving = false;
      _saveFailed = true;
    });
  }

  void _open(String type) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => LegalDocScreen(type: type)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(color: AppColors.goldBorder),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(20, 0, 20, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _ReminderHero(),
                    const SizedBox(height: 14),
                    _ReminderRulesPanel(
                      rules: [
                        l10n.rulesReminderPurpose,
                        l10n.rulesReminderSafety,
                        l10n.rulesReminderEnforcement,
                      ],
                    ),
                    const SizedBox(height: 10),
                    Divider(height: 1, color: AppColors.divider),
                    Center(
                      child: Wrap(
                        alignment: WrapAlignment.center,
                        children: [
                          _LegalAction(
                            label: 'Read Terms',
                            onTap: () => _open(LegalDocuments.terms.id),
                          ),
                          _LegalAction(
                            label: 'Read Privacy',
                            onTap: () => _open(LegalDocuments.privacy.id),
                          ),
                          _LegalAction(
                            label: 'Read Guidelines',
                            onTap: () => _open(LegalDocuments.community.id),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_saveFailed)
              Semantics(
                liveRegion: true,
                child: UiText(
                  'We could not save your acknowledgement. Check your connection and try again.',
                  style:
                      AppTypography.caption.copyWith(color: AppColors.errorRed),
                ),
              ),
            const SizedBox(height: 8),
            SilarahPrimaryButton(
              label: context.uiCopy('I understand'),
              isLoading: _saving,
              onTap: _acknowledge,
            ),
          ],
        ),
      ),
    );
  }
}

class _ReminderHero extends StatelessWidget {
  const _ReminderHero();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Row(
        children: [
          Icon(Icons.shield_outlined, size: 22, color: AppColors.premiumGold),
          const SizedBox(width: 10),
          Expanded(
            child: UiText(
              "A reminder about Silarah's rules",
              style:
                  AppTypography.userName.copyWith(fontSize: 19, height: 1.25),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReminderRulesPanel extends StatelessWidget {
  const _ReminderRulesPanel({required this.rules});

  final List<String> rules;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (final (index, rule) in rules.indexed)
          Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                      top: 7, start: 3, end: 12),
                  child:
                      Icon(Icons.circle, size: 5, color: AppColors.premiumGold),
                ),
                Expanded(
                  child: UiText.verbatim(
                    rule,
                    style:
                        AppTypography.body.copyWith(fontSize: 14, height: 1.45),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _LegalAction extends StatelessWidget {
  const _LegalAction({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: AppColors.champagneGold,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      ),
      child: UiText(
        label,
        textAlign: TextAlign.center,
        style: AppTypography.captionMedium.copyWith(
          color: AppColors.champagneGold,
          fontSize: 13,
        ),
      ),
    );
  }
}
