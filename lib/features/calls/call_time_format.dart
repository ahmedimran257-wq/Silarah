import 'package:intl/intl.dart';

/// Keep the full AM/PM marker in the app's English and Urdu call times.
/// Flutter's bundled Urdu time symbols can abbreviate it to a single letter.
/// Other languages retain their own clock, numerals and day periods.
DateFormat callClock(String locale) {
  final language = Intl.canonicalizedLocale(locale).split('_').first;
  if (language == 'ur' || language == 'en') {
    return DateFormat('h:mm a', 'en');
  }
  return DateFormat.jm(locale);
}

String callDateAndTime(String locale, DateTime at) =>
    '${DateFormat.yMMMd(locale).format(at)} ${callClock(locale).format(at)}';
