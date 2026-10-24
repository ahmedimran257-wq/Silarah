import 'package:silarah/l10n/ui_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/legal/fr/legal_documents_fr.dart';
import '../../../core/legal/legal_documents.dart';
import '../../../core/legal/public_site_links.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';

/// Renders the versioned policy catalogue used by onboarding and Settings.
///
/// Terms, Privacy and Refund have official French versions. They open in
/// French when the app language is French and can be switched either way.
class LegalDocScreen extends StatefulWidget {
  const LegalDocScreen({super.key, required this.type, this.preferFrench});

  final String type;

  /// Opens the French version first when one exists (Quebec Charter of the
  /// French language). `null` follows the app language.
  final bool? preferFrench;

  @override
  State<LegalDocScreen> createState() => _LegalDocScreenState();
}

class _LegalDocScreenState extends State<LegalDocScreen> {
  bool? _french;

  @override
  Widget build(BuildContext context) {
    final english = LegalDocuments.fromType(widget.type);
    final frenchVersion = LegalDocumentsFr.forSlug(english.slug);
    final french = frenchVersion != null &&
        (_french ??
            widget.preferFrench ??
            Localizations.localeOf(context).languageCode == 'fr');
    final document = french ? frenchVersion : english;
    return Scaffold(
      backgroundColor: AppColors.obsidianNight,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: context.uiCopy('Back'),
          onPressed: () => Navigator.of(context).pop(),
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: AppColors.pearlWhite,
            size: 20,
          ),
        ),
        title: UiText(
          context.uiCopy(document.title),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.screenTitle.copyWith(fontSize: 20),
        ),
        actions: [
          if (frenchVersion != null)
            TextButton(
              onPressed: () => setState(() => _french = !french),
              child: UiText(
                french ? 'English' : 'Français',
                style: AppTypography.caption.copyWith(
                  color: AppColors.champagneGold,
                ),
              ),
            ),
          IconButton(
            tooltip: context.uiCopy('Open official web version'),
            onPressed: () => _openOfficialWebVersion(
              context,
              document,
              french: french,
            ),
            icon: Icon(
              Icons.open_in_new_rounded,
              color: AppColors.champagneGold,
              size: 20,
            ),
          ),
          const SizedBox(width: AppDimensions.space8),
        ],
      ),
      body: SelectionArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _DocumentHeader(document: document),
              if (!french &&
                  Localizations.localeOf(context).languageCode != 'en') ...[
                const SizedBox(height: AppDimensions.space16),
                const _OfficialLanguageNotice(),
              ],
              const SizedBox(height: AppDimensions.space24),
              for (final section in document.sections)
                _PolicySection(section: section),
              const _ContactFooter(),
            ],
          ),
        ),
      ),
    );
  }

  static Future<void> _openOfficialWebVersion(
    BuildContext context,
    LegalDocument document, {
    required bool french,
  }) async {
    final uri = french
        ? PublicSiteLinks.frenchPolicy(document.slug)
        : PublicSiteLinks.policy(document.slug);
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;

    await Clipboard.setData(ClipboardData(text: uri.toString()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: UiText(
            context.uiCopy('Web address copied to your clipboard.'),
            style: TextStyle(
              color: AppColors.readableOn(AppColors.surfaceGlassHover),
            ),
          ),
          behavior: SnackBarBehavior.floating,
          backgroundColor: AppColors.surfaceGlassHover,
        ),
      );
  }
}

class _DocumentHeader extends StatelessWidget {
  const _DocumentHeader({required this.document});

  final LegalDocument document;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppDimensions.space20),
      decoration: BoxDecoration(
        color: AppColors.surfaceGlass,
        borderRadius: BorderRadius.circular(AppDimensions.radiusCard),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.policy_outlined,
                color: AppColors.champagneGold,
                size: 20,
              ),
              const SizedBox(width: AppDimensions.space10),
              Expanded(
                child: UiText(
                  context.uiCopy(document.title),
                  style: AppTypography.bodyMedium.copyWith(
                    color: AppColors.champagneGold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimensions.space12),
          UiText(
            document.summary,
            style: AppTypography.bodyMuted.copyWith(height: 1.55),
          ),
          const SizedBox(height: AppDimensions.space14),
          UiText(
            '${context.uiCopy('Effective')} '
            '${LegalDocuments.effectiveDate}  •  '
            '${context.uiCopy('Version')} ${LegalDocuments.version}',
            style: AppTypography.caption,
          ),
        ],
      ),
    );
  }
}

class _OfficialLanguageNotice extends StatelessWidget {
  const _OfficialLanguageNotice();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppDimensions.space14),
      decoration: BoxDecoration(
        color: AppColors.champagneGold.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
        border: Border.all(
          color: AppColors.champagneGold.withValues(alpha: 0.22),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.translate_rounded,
            color: AppColors.champagneGold,
            size: 20,
          ),
          const SizedBox(width: AppDimensions.space12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                UiText(
                  context.uiCopy('Official policy text'),
                  style: AppTypography.bodyMedium,
                ),
                const SizedBox(height: AppDimensions.space4),
                UiText(
                  context.uiCopy(
                    'The binding policy below is provided in English. Localized titles and navigation help you find each policy.',
                  ),
                  style: AppTypography.caption.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PolicySection extends StatelessWidget {
  const _PolicySection({required this.section});

  final LegalSection section;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimensions.space28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          UiText(section.title, style: AppTypography.bodyMedium),
          const SizedBox(height: AppDimensions.space8),
          Divider(color: AppColors.divider, height: 1),
          const SizedBox(height: AppDimensions.space12),
          UiText(
            section.body,
            style: AppTypography.body.copyWith(height: 1.7),
          ),
        ],
      ),
    );
  }
}

class _ContactFooter extends StatelessWidget {
  const _ContactFooter();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppDimensions.space16),
      decoration: BoxDecoration(
        color: AppColors.champagneGold.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
        border: Border.all(
          color: AppColors.champagneGold.withValues(alpha: 0.24),
        ),
      ),
      child: UiText(
        '${context.uiCopy('Questions')}: ${LegalDocuments.supportEmail}\n'
        '${context.uiCopy('Privacy requests')}: '
        '${LegalDocuments.privacyEmail}\n'
        '${context.uiCopy('Formal grievances')}: '
        '${LegalDocuments.grievanceEmail}',
        style: AppTypography.caption.copyWith(height: 1.7),
      ),
    );
  }
}
