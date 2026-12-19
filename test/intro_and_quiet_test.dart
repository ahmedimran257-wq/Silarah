import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/notification_prefs/notification_prefs_cubit.dart';
import 'package:silarah/core/cubits/notifications/notifications_cubit.dart';
import 'package:silarah/core/utils/notification_deep_link.dart';
import 'package:silarah/core/router/home_tab.dart';
import 'package:silarah/l10n/browse_copy.dart';

void main() {
  const pair = 'fe4c89ed-2349-482d-aa31-56056b362bf7';
  const link = 'silarah://before-nikah/$pair';
  test('opens only a valid introduction, never a paid chat or an outside link',
      () {
    expect(notificationDestinationPath(type: 'pilot_reply', deepLink: link),
        '/before-nikah/$pair');
    for (final path in [
      'silarah://chat/$pair',
      'silarah://before-nikah/invalid',
      'https://example.com',
      'silarah://before-nikah/$pair?untrusted=1',
      'silarah://before-nikah/$pair/extra'
    ]) {
      expect(notificationDestinationPath(type: 'pilot_reply', deepLink: path),
          HomeTab.chats.path);
    }
  });
  test('badge counts a pair once and ignores read, normal and old messages',
      () {
    NotificationItem row(String id,
            {String type = 'pilot_reply', bool read = false, int hours = 0}) =>
        NotificationItem(
            id: id,
            type: type,
            title: 'Silarah',
            body: '',
            time: DateTime.now().subtract(Duration(hours: hours)),
            deepLink: id == 'one' || id == 'two'
                ? link
                : 'silarah://before-nikah/$id',
            isRead: read);
    final state = NotificationsState(items: [
      row('one'),
      row('two'),
      row('three', read: true),
      row('four', hours: 25),
      row('five', type: 'new_message')
    ]);
    expect(state.unreadIntroductions, {link});
  });
  test('quiet hours preserve minutes and other switches after off and on',
      () async {
    final prefs = NotificationPrefsCubit();
    addTearDown(prefs.close);
    expect(prefs.state.quietHoursEnabled, isTrue);
    prefs.toggleNewMessage(false);
    prefs.setQuietHours(
        startHour: 22, startMinute: 45, endHour: 7, endMinute: 15);
    prefs.toggleQuietHours(false);
    expect(prefs.state.quietHoursEnabled, isFalse);
    expect(prefs.state.newMessage, isFalse);
    expect(
        NotificationPrefsCubit.quietTime(
            prefs.state.quietStartHour, prefs.state.quietStartMinute),
        '22:45');
    prefs.toggleQuietHours(true);
    expect(prefs.state.quietHoursEnabled, isTrue);
    expect(
        NotificationPrefsCubit.quietTime(
            prefs.state.quietEndHour, prefs.state.quietEndMinute),
        '07:15');
    expect(prefs.state.newMessage, isFalse);
    prefs.setQuietHours(startHour: 9, endHour: 9);
    expect(prefs.state.quietStartHour, 22);
    prefs.clear();
    expect(prefs.state.quietHoursEnabled, isTrue);
    expect(prefs.state.quietStartHour, 23);
    expect(prefs.state.quietEndHour, 8);
    expect(prefs.state.quietEndMinute, 0);
  });
  for (final key in [
    BrowseText.earlier,
    BrowseText.restart,
    BrowseText.allIndia,
    BrowseText.quietOn,
    BrowseText.quietOff,
    BrowseText.times,
    BrowseText.distinct
  ]) {
    test('translated ${key.name} in every app language', () {
      expect(browseCopy.length, 10);
      for (final code in browseCopy.keys.where((code) => code != 'en')) {
        expect(key.forLanguage(code), isNot(key.forLanguage('en')),
            reason: code);
      }
    });
  }
}
