import '../legal_documents.dart';
import 'privacy_fr.dart';
import 'refund_fr.dart';
import 'terms_fr.dart';

/// French versions of the contract documents a member accepts or relies on
/// when buying: Terms, Privacy Policy and Refund Policy. Quebec's Charter of
/// the French language requires these to be offered in French first.
abstract final class LegalDocumentsFr {
  static const all = <LegalDocument>[termsFr, privacyFr, refundFr];

  static LegalDocument? forSlug(String slug) {
    for (final document in all) {
      if (document.slug == slug) return document;
    }
    return null;
  }
}
