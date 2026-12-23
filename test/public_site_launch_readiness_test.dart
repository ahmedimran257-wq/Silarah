import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  late String home;

  setUpAll(() {
    home = File('site/index.html').readAsStringSync();
  });

  test('localized previews use the new captures and match their visible FAQs',
      () {
    for (final lang in ['en', 'hi', 'ur']) {
      final file = lang == 'en' ? 'site/index.html' : 'site/$lang/index.html';
      final html = File(file).readAsStringSync();
      final json =
          RegExp(r'<script type="application/ld\+json">([\s\S]+?)</script>')
              .firstMatch(html)!
              .group(1)!;
      final graph = (jsonDecode(json)['@graph'] as List).cast<Map>();
      final images =
          graph.singleWhere((item) => item['@type'] == 'ImageGallery')['image']
              as List;
      expect(images, hasLength(4));
      final markup = html.split('<body>').last;
      expect(markup, contains('Android 1.2.0'));
      expect(markup, isNot(contains('In testing')));
      expect(markup, isNot(contains('/assets/screens/')));
      for (final name in ['questions', 'introduction', 'bio', 'biodata']) {
        final path = '/assets/tour-53100/$lang-$name';
        for (final width in [360, 640]) {
          final url = '$path-$width.webp';
          expect(markup, contains(url));
          expect(File('site$url').lengthSync(), greaterThan(1000));
        }
        expect(images.map((image) => image['contentUrl']),
            contains('https://silarah.com$path-640.webp'));
      }
      final answers =
          graph.singleWhere((item) => item['@type'] == 'FAQPage')['mainEntity']
              as List;
      expect(answers, hasLength('<details>'.allMatches(markup).length));
      for (final item in answers) {
        final name = item['name'];
        final answer = item['acceptedAnswer']['text'];
        expect(markup, contains('<summary>$name</summary><p>$answer</p>'));
      }
    }
  });

  test('homepage has a real primary conversion path', () {
    const listing =
        'https://play.google.com/store/apps/details?id=com.silarah.app';
    for (final lang in ['en', 'hi', 'ur']) {
      final prefix = lang == 'en' ? 'site' : 'site/$lang';
      final page = File('$prefix/index.html').readAsStringSync();
      final download = '$listing&amp;referrer=utm_source%3Dsilarah'
          '%26utm_medium%3Dwebsite%26utm_campaign%3Dhome_$lang';
      expect('href="$download"'.allMatches(page), hasLength(3));
      expect(
          page,
          contains(
              'class="play-badge" href="$download"><img src="/assets/google-play-$lang.png"'));
      expect(File('site/assets/google-play-$lang.png').existsSync(), isTrue);
    }
    expect(home, contains('href="#experience"'));
    expect(home, isNot(contains('Visit Help Center')));
  });

  test('the day pass and separately priced minute pack are distinct products',
      () {
    final graph = (jsonDecode(RegExp(
      r'<script type="application/ld\+json">([\s\S]+?)</script>',
    ).firstMatch(home)!.group(1)!)['@graph'] as List)
        .cast<Map>();
    final offers =
        graph.singleWhere((page) => page['offers'] is List)['offers'] as List;
    for (final entry in {
      '24-hour Premium pass': '15',
      '20 voice call minutes': '19',
    }.entries) {
      final item = offers.singleWhere((offer) => offer['name'] == entry.key);
      expect(item['price'], entry.value);
      expect(item['priceCurrency'], 'INR');
    }
    final price = File('site/pricing/index.html').readAsStringSync();
    expect(price, contains('id="day-pass"'));
    expect(price, contains('No automatic renewal.'));
    expect(price, contains('No call minutes included.'));
    expect(price, contains('The 20-minute call pack costs ₹19.'));
    expect(price, contains('A minute pack does not unlock Premium.'));
    expect(price, contains('30 call minutes every 30 days'));
    expect(price, isNot(contains('either Premium plan')));
    for (final page in [
      home,
      price,
      File('site/llms.txt').readAsStringSync()
    ]) {
      expect(page, isNot(contains('Premium includes 30 minutes')));
    }
  });

  test('launch advice appears beside all plan prices in each language', () {
    for (final entry in {
      'site/index.html': 'before buying Premium',
      'site/pricing/index.html': 'before buying Premium',
      'site/hi/index.html': 'प्रीमियम खरीदने से पहले',
      'site/ur/index.html': 'پریمیم خریدنے سے پہلے',
    }.entries) {
      final html = File(entry.key).readAsStringSync();
      final card = html.split('<article class="premium-card">').last;
      final pricesAndAdvice =
          card.split('</section>').first.split('<ul>').first;
      final options = entry.key == 'site/pricing/index.html'
          ? html.split('id="day-pass"').last.split('<ul>').first
          : pricesAndAdvice;
      for (final text in ['₹15', '₹299', '₹749', entry.value]) {
        expect(options, contains(text), reason: entry.key);
      }
    }
  });

  test('free filter access is versioned separately from daily browsing', () {
    for (final (file, free, version, filters, saves, oldClaim) in [
      (
        'site/index.html',
        'state, city or village for free',
        'Free in Android 1.1.5 and later',
        'All Discovery filters are free',
        'three searches per account on this device',
        'Distance radius and trust filters'
      ),
      (
        'site/pricing/index.html',
        'state, city or village for free',
        'Free in Android 1.1.5 and later',
        'All Discovery filters are free',
        'three searches per account on this device',
        'Save multiple filter presets'
      ),
      (
        'site/hi/index.html',
        'पूरे भारत में मुफ़्त',
        'Android 1.1.5 और उसके बाद के संस्करणों में',
        'सभी फ़िल्टर मुफ़्त हैं',
        'तीन खोजें',
        'दूरी का दायरा और भरोसे से जुड़े फ़िल्टर'
      ),
      (
        'site/ur/index.html',
        'پورے بھارت میں مفت',
        'اینڈرائیڈ <bdi>1.1.5</bdi> اور اس کے بعد کے ورژنز میں',
        'تمام فلٹرز مفت ہیں',
        'تین تلاشیں',
        'فاصلے کی حد اور اعتماد کے فلٹر'
      ),
    ]) {
      final html = File(file).readAsStringSync().split('<body>').last;
      final beforePremium = html.split('<article class="premium-card">').first;
      for (final fact in [free, version, filters, saves]) {
        expect(beforePremium, contains(fact), reason: file);
      }
      expect(html, isNot(contains(oldClaim)), reason: file);
    }
  });

  test('versioned filter guidance stays consistent across guides and metadata',
      () {
    for (final file in [
      'site/index.html',
      'site/hi/index.html',
      'site/ur/index.html',
      'site/pricing/index.html',
      'site/llms.txt',
      'site/muslim-matrimony-india/index.html',
      'site/muslim-matrimony-for-women/index.html',
      'site/muslim-matrimony-hyderabad/index.html',
    ]) {
      final text = File(file).readAsStringSync();
      expect(text, contains('1.1.5'), reason: file);
      for (final stale in [
        'coming in 1.1.5',
        'upcoming 1.1.5',
        'upcoming android 1.1.5',
        'pending google play release',
        'with premium, you can also search within a distance',
      ]) {
        expect(text.toLowerCase(), isNot(contains(stale)), reason: file);
      }
    }
    for (final (page, answer) in [
      ('hyderabad', 'filter by distance for free'),
      ('for-women', 'From Android 1.1.5, all Discovery filters are free'),
    ]) {
      final html =
          File('site/muslim-matrimony-$page/index.html').readAsStringSync();
      final parts = html.split('</head>');
      expect(parts.first, contains(answer), reason: 'FAQ schema on $page');
      expect(parts.last, contains(answer), reason: 'Visible FAQ on $page');
    }
  });

  test('each listing discloses free filters, local search limits and pack loss',
      () {
    final notes =
        File('release/play-store/whats-new-50700.txt').readAsStringSync();
    for (final (locale, filters, limit, loss) in [
      (
        'en-US',
        'All Discovery filters are',
        'three searches per account on this device',
        'Deleting your account forfeits unused minutes'
      ),
      (
        'hi-IN',
        'सभी फ़िल्टर मुफ़्त हैं',
        'इस डिवाइस पर तीन खोजें',
        'मिटाने पर'
      ),
      (
        'ur',
        'تمام فلٹرز مفت ہیں',
        'اس ڈیوائس پر تین تلاشیں',
        'اکاؤنٹ حذف کرنے پر'
      ),
    ]) {
      final file =
          File('release/play-store/listing-$locale.md').readAsStringSync();
      final body = file.split('## Full description (max 4000)').last.trim();
      final short = file
          .split('## Short description (max 80)')
          .last
          .split('## Full description')
          .first
          .trim();
      final note =
          notes.split('<$locale>').last.split('</$locale>').first.trim();
      expect(short.length, inInclusiveRange(1, 80), reason: locale);
      expect(body.length, inInclusiveRange(1, 4000), reason: locale);
      expect(note.length, inInclusiveRange(1, 500), reason: locale);
      for (final fact in [filters, limit]) {
        expect(body, contains(fact), reason: locale);
        expect(note, contains(fact), reason: locale);
      }
      expect(body, contains(loss), reason: locale);
    }
  });

  test('safety guides explain the app verifies email only', () {
    for (final entry in {
      'site': 'Silarah does not verify phone numbers.',
      'site/hi': 'सिलाराह फ़ोन नंबर की जाँच नहीं करता।',
      'site/ur': 'سلارہ فون نمبر کی تصدیق نہیں کرتی۔',
    }.entries) {
      final guide = File(
        '${entry.key}/guides/muslim-matrimony-safety/index.html',
      ).readAsStringSync();
      expect(guide, contains(entry.value));
    }
  });

  test('verification language does not confuse liveness with identity', () {
    expect(home, contains('Photo verified'));
    expect(home, contains('not legal identity verification'));
    expect(home, isNot(contains('Verified identities')));
  });

  test('homepage contains substantive discovery, privacy and safety content',
      () {
    for (final phrase in <String>[
      'Create a profile for yourself or a family member',
      'Browse across India',
      'An interest must be accepted before chat or calls open',
      'Share your photo with everyone',
      'after mutual interest',
      'only with people whose requests you approve',
      'Block and report',
      'aged 18 or older',
    ]) {
      expect(home, contains(phrase), reason: phrase);
    }
  });

  test('launch-critical public routes are present and indexable', () {
    for (final slug in <String>[
      'about',
      'safety',
      'faq',
      'delete-account',
      'child-safety',
    ]) {
      final page = File('site/$slug/index.html');
      expect(page.existsSync(), isTrue, reason: page.path);
      final html = page.readAsStringSync();
      expect(html, contains('https://silarah.com/$slug/'));
      expect(html.toLowerCase(), isNot(contains('coming soon')));
    }
  });

  test('account deletion can be initiated outside the app', () {
    final deletion = File('site/delete-account/index.html').readAsStringSync();
    expect(deletion, contains('mailto:privacy@silarah.com'));
    expect(deletion, contains('Request account deletion'));
    expect(deletion, contains('What is deleted'));
    expect(deletion, contains('What may be retained'));
  });

  test('child safety standards expose enforcement and a contact', () {
    final safety = File('site/child-safety/index.html').readAsStringSync();
    expect(safety, contains('strictly for adults aged 18 and over'));
    expect(safety, contains('CSAM'));
    expect(safety, contains('safety@silarah.com'));
    expect(safety, contains('permanently ban'));
  });

  test('SEO and social metadata are complete', () {
    for (final marker in <String>[
      'rel="canonical"',
      'property="og:title"',
      'property="og:description"',
      'name="twitter:card"',
      '"@type": "Organization"',
      '"@type": "FAQPage"',
    ]) {
      expect(home, contains(marker), reason: marker);
    }

    final robots = File('site/robots.txt').readAsStringSync();
    final sitemap = File('site/sitemap.xml').readAsStringSync();
    expect(robots, contains('https://silarah.com/sitemap.xml'));
    expect(sitemap, contains('https://silarah.com/delete-account/'));
    expect(sitemap, contains('https://silarah.com/child-safety/'));
  });

  test('public site uses the signed Android brand and is not installable', () {
    expect(home, contains('class="brand"'));
    expect(home, contains('<img'));
    expect(home, contains('Sample screens with fictional profiles'));
    expect(home, contains('not members or testimonials'));
    expect(home, contains('href="/favicon-48.png"'));
    expect(home, contains('/assets/silarah-app-icon-v2.png'));
    expect(home, isNot(contains('site.webmanifest')));
    expect(home, isNot(contains('brand-gold-s.svg')));
    expect(File('site/favicon-48.png').existsSync(), isTrue);
    expect(File('site/assets/silarah-wordmark-v2.png').existsSync(), isTrue);
  });

  test('Android handoff opens Google Play only once the public listing exists',
      () {
    final worker = File('site-app/_worker.js').readAsStringSync();
    expect(worker,
        contains('https://play.google.com/store/apps/details?id=\${PACKAGE}'));
    expect(worker, contains("const PACKAGE = 'com.silarah.app';"));
    // Only a real listing page counts; 404s and errors keep the holding page.
    expect(worker, contains('response.status !== 200'));
    expect(worker, contains("return 'not-live';"));
    expect(worker, contains('env.ASSETS.fetch(request)'));
    expect(worker, contains("'cache-control': 'no-store'"));
  });

  test('Android handoff is truthful, non-indexable and never starts web auth',
      () {
    final launch = File('site-app/index.html').readAsStringSync();
    expect(launch, contains('Silarah for Android'));
    expect(launch, contains('noindex,nofollow,noarchive'));
    expect(launch, contains('Public downloads will open here'));
    expect(launch, contains('Email us about Android access'));
    expect(launch, isNot(contains('unfinished web build')));
    expect(launch, isNot(contains('site.webmanifest')));
    expect(launch, isNot(contains('main.dart.js')));
    expect(launch, isNot(contains('firebase')));
  });

  test('web identity assets are generated from the signed app icon', () {
    final generator = File('tool/generate_silarah_icon.py').readAsStringSync();
    expect(generator, contains('assets/icon/app_icon.png'));
    expect(generator, contains('site/assets/silarah-app-icon-v2.png'));
    expect(generator, isNot(contains('ImageFont')));
    expect(generator, isNot(contains('brand-gold-s')));
  });

  test('every public page uses current brand, launch copy and privacy identity',
      () {
    final pages = Directory('site')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.html'));

    for (final page in pages) {
      final html = page.readAsStringSync();
      for (final retired in <String>[
        'brand-gold-s',
        'silarah-icon.png',
        'site.webmanifest',
        'Open Silarah',
        'Start your profile',
        'Get Silarah',
        'Imran Ahmed',
        'individual developer',
        '₹300',
      ]) {
        expect(html, isNot(contains(retired)),
            reason: '${page.path} contains retired copy: $retired');
      }
    }
  });

  test('every root-relative public asset and route resolves locally', () {
    final pages = Directory('site')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.html'));
    final references = RegExp(r'''(?:href|src)="(/[^"#]*)"''');

    for (final page in pages) {
      final html = page.readAsStringSync();
      for (final match in references.allMatches(html)) {
        final raw = match.group(1)!;
        final clean = raw.split('?').first;
        if (clean == '/') {
          expect(File('site/index.html').existsSync(), isTrue);
          continue;
        }
        final relative = clean.substring(1);
        final file = File('site/$relative');
        final directoryIndex = File('site/$relative/index.html');
        expect(file.existsSync() || directoryIndex.existsSync(), isTrue,
            reason: '${page.path} references missing $clean');
      }
    }
  });
}
