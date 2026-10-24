import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/legal/legal_documents.dart';
import 'package:silarah/l10n/ui_copy.dart';

void main() {
  String source(String path) => File(path).readAsStringSync();
  String body(LegalDocument doc) =>
      doc.sections.map((section) => '${section.title} ${section.body}').join(' ');

  test('terms carry US and Canada regional rights in app and on the site', () {
    final terms = body(LegalDocuments.terms);
    final site = source('site/terms/index.html');
    for (final copy in [terms, site]) {
      expect(copy, contains('Additional terms for members in the United States'));
      expect(copy, contains('midnight of the third business day'));
      expect(copy, contains('within 10 days after we receive your notice'));
      expect(copy, contains('consent to the jurisdiction of the federal district court'));
      expect(copy, contains('does not conduct criminal background screenings'));
      expect(copy, contains('Copyright notice'));
      expect(copy, contains('within 48 hours'));
      expect(copy, contains('nothing in these Terms requires arbitration'));
      expect(copy, contains('Additional terms for members in Canada'));
      expect(copy, contains('Quebec Consumer Protection Act'));
    }
  });

  test('privacy covers biometric, US state and Canadian rights', () {
    final privacy = body(LegalDocuments.privacy);
    final site = source('site/privacy/index.html');
    for (final copy in [privacy, site]) {
      expect(copy, contains('Photo check and biometric information'));
      expect(copy, contains('not offered to members in Illinois, Texas or Washington'));
      expect(copy, contains('We do not sell personal information'));
      expect(copy, contains('Privacy appeal'));
      expect(copy, contains('person in charge of the protection of personal information'));
      expect(copy, contains('Commission d’accès à l’information'));
      expect(copy, contains('Tokyo, Japan'));
      expect(copy, contains('We do not collect or store precise geolocation'));
      expect(copy, contains('Personalised ranking'));
      expect(copy, contains('biometric data policy'));
      expect(copy, contains('legal or similarly significant effects'));
    }
  });

  test('every policy page shows the 2.6.0 version and date', () {
    expect(LegalDocuments.version, '2.6.0');
    for (final slug in LegalDocuments.all.map((doc) => doc.slug)) {
      final html = source('site/$slug/index.html');
      expect(html, contains('2.6.0'), reason: slug);
      expect(html, contains(LegalDocuments.effectiveDate), reason: slug);
      expect(html, isNot(contains('2.5.0')), reason: slug);
    }
  });

  test('US members give written consent before the camera opens', () {
    final screen = source(
      'lib/features/verification/screens/badge_verification_screen.dart',
    );
    final start = screen.indexOf('Future<void> _start()');
    final consent = screen.indexOf('status.consentRequired', start);
    final camera = screen.indexOf('await _initializeCamera()', start);
    expect(consent, greaterThan(start));
    expect(consent, lessThan(camera));
    expect(screen, contains('await _service.recordConsent()'));
    final migration =
        source('supabase/migrations/271_policy_260_regional_consents.sql');
    expect(migration, contains("'photo_check_biometric'"));
    expect(migration, contains("RAISE EXCEPTION ''photo_check_consent_required''"));
    expect(migration, contains("IN ('2.4.0', '2.5.0', '2.6.0')"));
  });

  test('consent screen copy is translated in every UI locale', () {
    final screen = source(
      'lib/features/verification/screens/badge_verification_screen.dart',
    );
    final notice = RegExp(r"'(Before the camera opens:[^']+)'")
        .firstMatch(screen)!
        .group(1)!;
    for (final locale in ['ar', 'bn', 'de', 'fr', 'hi', 'id', 'ms', 'tr', 'ur']) {
      for (final text in ['Your consent for the photo check', notice, 'I agree']) {
        expect(UiCopy.hasTranslation(locale, text), isTrue,
            reason: '$locale: $text');
      }
    }
  });
}
