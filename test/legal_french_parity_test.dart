import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/legal/fr/legal_documents_fr.dart';
import 'package:silarah/core/legal/legal_documents.dart';

void main() {
  String number(String title) => title.split(' ').first;

  test('French contract documents mirror the English sections', () {
    expect(LegalDocumentsFr.all.map((doc) => doc.slug),
        ['terms', 'privacy', 'refund-policy']);
    for (final french in LegalDocumentsFr.all) {
      final english = LegalDocuments.fromType(french.slug);
      expect(french.id, english.id);
      expect(french.sections.length, english.sections.length,
          reason: french.slug);
      for (var i = 0; i < english.sections.length; i++) {
        expect(number(french.sections[i].title),
            number(english.sections[i].title),
            reason: '${french.slug} section ${i + 1}');
        // A translation that loses whole sentences is a drafting error.
        final ratio = french.sections[i].body.length /
            english.sections[i].body.length;
        expect(ratio, inInclusiveRange(0.9, 1.6),
            reason: '${french.slug}: ${french.sections[i].title}');
      }
    }
  });

  test('French documents keep the regional commitments', () {
    String body(String slug) => LegalDocumentsFr.forSlug(slug)!
        .sections
        .map((section) => section.body)
        .join(' ');
    expect(body('terms'), contains('troisième jour ouvrable'));
    expect(body('privacy'), contains('Classement personnalisé'));
    expect(body('terms'), contains('Loi sur la protection du consommateur du Québec'));
    expect(body('terms'), contains('n’impose l’arbitrage'));
    expect(body('privacy'), contains('Commission d’accès à l’information'));
    expect(body('privacy'), contains('Illinois, du Texas ou de l’État de Washington'));
    expect(body('refund-policy'), contains('Google Play Console'));
  });

  test('French site pages are published with the current version', () {
    for (final slug in ['terms', 'privacy', 'refund-policy']) {
      final html = File('site/fr/$slug/index.html').readAsStringSync();
      expect(html, contains('lang="fr-CA"'));
      expect(html, contains('Version ${LegalDocuments.version}'));
      expect(html, contains('https://silarah.com/fr/$slug/'));
      final english = File('site/$slug/index.html').readAsStringSync();
      expect(english, contains('hreflang="fr" href="https://silarah.com/fr/$slug/"'));
      expect(File('site/sitemap.xml').readAsStringSync(),
          contains('https://silarah.com/fr/$slug/'));
    }
  });

  test('legal screen offers the French version', () {
    final screen =
        File('lib/features/home/screens/legal_doc_screen.dart').readAsStringSync();
    expect(screen, contains('LegalDocumentsFr.forSlug(english.slug)'));
    expect(screen, contains("french ? 'English' : 'Français'"));
    expect(screen, contains('PublicSiteLinks.frenchPolicy(document.slug)'));
  });
}
