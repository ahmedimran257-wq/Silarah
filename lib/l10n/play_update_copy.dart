import 'package:flutter/widgets.dart';

enum UpdateText {
  available,
  update,
  later,
  check,
  current;

  String call(BuildContext context) =>
      (labels[Localizations.localeOf(context).languageCode] ??
          labels['en']!)[index];

  static const labels = {
    'en': [
      'A new version is available',
      'Update',
      'Remind me tomorrow',
      'Check for updates',
      'You’re up to date'
    ],
    'hi': [
      'नया वर्शन उपलब्ध है',
      'अपडेट करें',
      'कल याद दिलाएँ',
      'अपडेट देखें',
      'आपके पास नया वर्शन है'
    ],
    'ur': [
      'نیا ورژن دستیاب ہے',
      'اپ ڈیٹ کریں',
      'کل یاد دلائیں',
      'اپ ڈیٹ چیک کریں',
      'آپ کا ورژن تازہ ہے'
    ],
    'bn': [
      'নতুন সংস্করণ এসেছে',
      'আপডেট করুন',
      'কাল মনে করিয়ে দিন',
      'আপডেট দেখুন',
      'সর্বশেষ সংস্করণ ব্যবহার করছেন'
    ],
    'ar': [
      'يتوفر إصدار جديد',
      'تحديث',
      'ذكّرني غدًا',
      'التحقق من التحديثات',
      'لديك أحدث إصدار'
    ],
    'id': [
      'Versi baru tersedia',
      'Perbarui',
      'Ingatkan besok',
      'Periksa pembaruan',
      'Versi Anda sudah terbaru'
    ],
    'ms': [
      'Versi baharu tersedia',
      'Kemas kini',
      'Ingatkan esok',
      'Semak kemas kini',
      'Anda menggunakan versi terkini'
    ],
    'fr': [
      'Nouvelle version disponible',
      'Mettre à jour',
      'Me rappeler demain',
      'Vérifier les mises à jour',
      'Votre application est à jour'
    ],
    'de': [
      'Neue Version verfügbar',
      'Aktualisieren',
      'Morgen erinnern',
      'Nach Updates suchen',
      'Deine App ist aktuell'
    ],
    'tr': [
      'Yeni sürüm mevcut',
      'Güncelle',
      'Yarın hatırlat',
      'Güncellemeleri kontrol et',
      'Uygulamanız güncel'
    ],
  };
}
