// SILARAH — Dating safety awareness notice
//
// Several US state online-dating laws require a safety awareness notice and a
// disclosure of whether criminal background checks are performed. Members see
// it once, before their first conversation; it stays on the Safety Center.
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/l10n/ui_copy.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/overlays/silarah_dialog.dart';

const _acknowledgedKey = 'silarah_dating_safety_notice_v1';

Future<void> showDatingSafetyNoticeIfNeeded(BuildContext context) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_acknowledgedKey) == true || !context.mounted) return;
    await showSilarahDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimensions.radiusCard),
          side: BorderSide(color: AppColors.cardBorder),
        ),
        title: UiText(
          dialogContext.uiCopy('Before you start chatting'),
          style: AppTypography.bodyMedium,
        ),
        content: SingleChildScrollView(
          child: UiText(
            dialogContext.uiCopy(
              'Silarah does not conduct criminal background checks on members. Keep conversations in the app until trust develops, never send money or share financial details, involve trusted people, and meet only in public places. Report anyone who makes you feel unsafe.',
            ),
            style: AppTypography.bodyMuted,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: UiText(dialogContext.uiCopy('I understand')),
          ),
        ],
      ),
    );
    await prefs.setBool(_acknowledgedKey, true);
  } catch (error) {
    debugPrint('[DatingSafetyNotice] Notice unavailable: $error');
  }
}
