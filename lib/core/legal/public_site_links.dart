abstract final class PublicSiteLinks {
  static const origin = 'https://silarah.com';
  static final app = Uri.parse('https://app.silarah.com/');
  static final about = Uri.parse('$origin/about/');
  static final safety = Uri.parse('$origin/safety/');
  static final faq = Uri.parse('$origin/faq/');
  static final help = Uri.parse('$origin/help/');
  static final legal = Uri.parse('$origin/legal/');
  static final deleteAccount = Uri.parse('$origin/delete-account/');
  static final googlePlaySubscriptions = Uri.parse(
    'https://play.google.com/store/account/subscriptions?package=com.silarah.app',
  );
  static final googlePlayRefundRequest = Uri.parse(
    'https://support.google.com/googleplay/workflow/9813244',
  );

  static Uri policy(String slug) => Uri.parse('$origin/$slug/');
  static Uri frenchPolicy(String slug) => Uri.parse('$origin/fr/$slug/');
}
