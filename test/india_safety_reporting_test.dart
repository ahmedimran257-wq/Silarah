import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/block_report/block_report_state.dart';
import 'package:silarah/core/legal/legal_documents.dart';
import 'package:silarah/core/legal/legal_translations.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/ui_copy.dart';

void main() {
  test('urgent reports have optional context and localized, honest receipts',
      () {
    expect(ReportReason.values.map((e) => e.key).toSet(),
        hasLength(ReportReason.values.length));
    for (final locale in AppLocalizations.supportedLocales) {
      for (final reason in [
        ReportReason.intimateImage,
        ReportReason.impersonation
      ]) {
        expect(reason.requestsContext, isTrue);
        for (final copy in [
          reason.label,
          reason.detail,
          'Report reference',
          'Gallery photo #{number}',
          'Identify the profile or message. Do not send images.',
          'This profile has been hidden from your feed.',
          'Optional. Say where it appears. Do not send images.'
        ]) {
          expect(UiCopy.hasTranslation(locale.languageCode, copy), isTrue,
              reason: '$locale $copy');
        }
      }
    }
    for (final name in ['widgets/report_bottom_sheet', 'screens/chat_screen']) {
      final text = File('lib/features/home/$name.dart').readAsStringSync();
      expect(text, isNot(contains('within 48 hours')));
    }
  });
  test('no account, no sensitive attachments, and an action deadline', () {
    final section = LegalDocuments.photoModeration.sections.last;
    final html =
        File('site/photo-moderation-policy/index.html').readAsStringSync();
    expect(html, contains(section.body));
    expect(section.body, contains('within two hours of receipt'));
    expect(section.body, contains('disable access'));
    expect(html, contains('mailto:safety@silarah.com?subject=Urgent'));
    expect(html, isNot(contains('city and a screenshot')));
    for (final lang in LegalTranslations.languages) {
      final local = LegalTranslations.of('photo-moderation-policy', lang)!;
      expect(local.sections.single.body, contains('safety@silarah.com'));
      expect(local.sections.single.body, contains('3(2)(b)'));
    }
  });
}
