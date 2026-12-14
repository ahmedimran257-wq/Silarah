import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/auth/auth_state.dart';
import 'package:silarah/core/router/app_router.dart';
import 'package:silarah/core/router/notification_navigation.dart';
import 'package:silarah/core/utils/notification_deep_link.dart';

class _ReminderAuth extends AuthCubit {
  void seed(AuthState value) => emit(value);
}

void main() {
  for (final step in [0, 1, 2, 3, 4, 5, -1]) {
    testWidgets('signup push follows the saved signup step $step',
        (tester) async {
      final state = AuthAuthenticated(
        userId: 'fixture',
        onboardingStep: step,
      );
      await _expectRoute(tester, state, 'signup_reminder',
          onboardingPathForStep(step.clamp(0, 4)));
    });
  }

  testWidgets('resume invitation only opens Profile', (tester) async {
    const member = AuthAuthenticated(
      userId: 'fixture',
      onboardingStep: 5,
      onboardingCompleted: true,
    );
    await _expectRoute(tester, member, 'resume_invite', '/home?tab=profile');
  });

  testWidgets('a signed-out recipient must authenticate', (tester) async {
    await _expectRoute(
      tester,
      const AuthUnauthenticated(),
      'resume_invite',
      AppRoutes.splash,
    );
  });
}

// Use the shipped app's push resolver, navigator and real auth redirects
// without loading live member data or rendering the destination page.
Future<void> _expectRoute(
    WidgetTester tester, AuthState state, String type, String expected) async {
  final auth = _ReminderAuth()..seed(state);
  final router = buildAppRouter(auth, initialLocation: AppRoutes.boot);
  addTearDown(() async {
    router.dispose();
    await auth.close();
  });
  await tester.pumpWidget(const MaterialApp(home: SizedBox()));
  final path = notificationDestinationPath(
    type: type,
    deepLink: 'silarah://profile',
  );
  expect(path, '/home?tab=profile');
  navigateFromPushNotification(router, path!);
  final result =
      await router.routeInformationParser.parseRouteInformationWithDependencies(
    router.routeInformationProvider.value,
    tester.element(find.byType(ScaffoldMessenger)),
  );
  expect(result.uri.toString(), expected);
}
