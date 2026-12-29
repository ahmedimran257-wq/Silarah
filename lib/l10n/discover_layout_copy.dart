import 'package:flutter/widgets.dart';

/// Short toolbar labels have to fit alongside the active location.
class DiscoverLayoutCopy {
  const DiscoverLayoutCopy(this.privatePhoto, this.filters, this.saved);
  final String privatePhoto;
  final String filters;
  final String saved;

  static DiscoverLayoutCopy of(BuildContext context) =>
      switch (Localizations.localeOf(context).languageCode) {
        'ar' => const DiscoverLayoutCopy('صورة خاصة', 'الفلاتر', 'المحفوظات'),
        'bn' =>
          const DiscoverLayoutCopy('ব্যক্তিগত ছবি', 'ফিল্টার', 'সংরক্ষিত'),
        'de' => const DiscoverLayoutCopy('Privates Foto', 'Filter', 'Gemerkt'),
        'fr' => const DiscoverLayoutCopy('Photo privée', 'Filtres', 'Favoris'),
        'hi' => const DiscoverLayoutCopy('निजी फ़ोटो', 'फ़िल्टर', 'सेव किए गए'),
        'id' => const DiscoverLayoutCopy('Foto pribadi', 'Filter', 'Tersimpan'),
        'ms' =>
          const DiscoverLayoutCopy('Foto peribadi', 'Penapis', 'Disimpan'),
        'tr' =>
          const DiscoverLayoutCopy('Gizli fotoğraf', 'Filtreler', 'Kayıtlı'),
        'ur' => const DiscoverLayoutCopy('نجی تصویر', 'فلٹرز', 'محفوظ'),
        _ => const DiscoverLayoutCopy('Private photo', 'Filters', 'Saved'),
      };
}
