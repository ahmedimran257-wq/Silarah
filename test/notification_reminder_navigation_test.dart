import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:silarah/core/cubits/notifications/notifications_cubit.dart';
import 'package:silarah/core/router/notification_navigation.dart';
import 'package:silarah/features/home/screens/notifications_screen.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

class _ReminderInbox extends NotificationsCubit {
  _ReminderInbox() {
    emit(NotificationsState(items: [
      NotificationItem(
        id: '455533ed-b96b-41b6-89c2-1789fdd8f4c5',
        type: 'inactive_nudge',
        title: 'Activity reminder',
        body: 'Browse profiles in Discover when you have a moment.',
        time: DateTime.now(),
        deepLink: 'silarah://discover',
      ),
    ]));
  }
}

void main() {
  testWidgets('repeated reminders reselect the tab without changing the URI',
      (tester) async {
    const path = '/home?tab=discover';
    final router = GoRouter(
      initialLocation: path,
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, state) => Text('request ${state.extra}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    navigateFromPushNotification(router, path);
    await tester.pumpAndSettle();
    final first = router.routerDelegate.currentConfiguration.extra;
    expect(first, isA<int>());
    openNotificationHomeTab(router, path);
    await tester.pumpAndSettle();
    final route = router.routerDelegate.currentConfiguration;
    expect(route.uri.toString(), path);
    expect(route.extra, isNot(first));
    expect(find.text('request ${route.extra}'), findsOneWidget);
    expect(router.canPop(), isFalse);
  });

  for (final start in ['discover', 'profile']) {
    testWidgets('reminder from $start closes the inbox and lands on Discover',
        (tester) async {
      final inbox = _ReminderInbox();
      addTearDown(inbox.close);
      final router = GoRouter(
        initialLocation: '/home?tab=$start',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, state) =>
                Text('tab ${state.uri.queryParameters['tab']}'),
          ),
          GoRoute(
            path: '/notifications',
            builder: (_, __) => const NotificationsScreen(),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(BlocProvider<NotificationsCubit>.value(
        value: inbox,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ));
      await tester.pumpAndSettle();
      router.push('/notifications');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Activity reminder'));
      await tester.pumpAndSettle();
      expect(inbox.state.unreadCount, 0);
      expect(find.byType(NotificationsScreen), findsNothing);
      expect(find.text('tab discover'), findsOneWidget);
      expect(router.canPop(), isFalse);
    });
  }
}
