import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/block_report/block_report_state.dart';
import 'package:silarah/l10n/ui_copy.dart';

void main() {
  String source(String path) => File(path).readAsStringSync();
  const locales = ['ar', 'bn', 'de', 'fr', 'hi', 'id', 'ms', 'tr', 'ur'];

  test('members can report intimate images with a 48-hour deadline', () {
    expect(ReportReason.values.map((reason) => reason.key),
        contains('intimate_image'));
    final migration =
        source('supabase/migrations/270_intimate_image_reports.sql');
    expect(migration, contains("now() + interval '48 hours'"));
    expect(migration, contains("ORDER BY (r.reason = ''intimate_image'') DESC"));
    expect(source('lib/core/widgets/overlays/silarah_bottom_sheet.dart'),
        contains("('intimate_image', "));
  });

  test('chat shows the background-check disclosure before first use', () {
    final chat = source('lib/features/home/screens/chat_screen.dart');
    expect(chat, contains('showDatingSafetyNoticeIfNeeded(context)'));
    final notice =
        source('lib/features/home/widgets/dating_safety_notice.dart');
    expect(notice,
        contains('Silarah does not conduct criminal background checks'));
    final site = source('site/safety/index.html');
    expect(site, contains('No criminal background checks'));
    expect(site, contains('within 48 hours'));
  });

  test('new safety copy is translated in every UI locale', () {
    const reason = ReportReason.intimateImage;
    for (final text in [
      reason.label,
      reason.detail,
      'Before you start chatting',
      'Silarah does not conduct criminal background checks on members. Keep conversations in the app until trust develops, never send money or share financial details, involve trusted people, and meet only in public places. Report anyone who makes you feel unsafe.',
      'I understand',
    ]) {
      for (final locale in locales) {
        expect(UiCopy.hasTranslation(locale, text), isTrue,
            reason: '$locale: $text');
      }
    }
  });
}
