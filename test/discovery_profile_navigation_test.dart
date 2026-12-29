import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/core/cubits/account_standing/account_standing_cubit.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/block_report/block_report_cubit.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_cubit.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_state.dart';
import 'package:silarah/core/cubits/interests/interests_cubit.dart';
import 'package:silarah/core/cubits/notifications/notifications_cubit.dart';
import 'package:silarah/core/cubits/subscription/subscription_cubit.dart';
import 'package:silarah/core/models/discovery_profile.dart';
import 'package:silarah/core/theme/app_colors.dart';
import 'package:silarah/core/theme/app_theme.dart';
import 'package:silarah/core/widgets/cards/silarah_profile_card.dart';
import 'package:silarah/features/home/screens/discovery_feed_screen.dart';
import 'package:silarah/features/home/screens/profile_detail_screen.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

const _first = FeedProfile(
  profile: DiscoveryProfile(
    id: '00000000-0000-0000-0000-000000000456',
    firstName: 'Amina',
    lastNameInitial: 'K',
    age: 27,
    cityName: 'Hyderabad',
  ),
);

const _second = FeedProfile(
  profile: DiscoveryProfile(
    id: '00000000-0000-0000-0000-000000000789',
    firstName: 'Sara',
    lastNameInitial: 'K',
    age: 28,
    cityName: 'Delhi',
  ),
);

class _Feed extends DiscoveryFeedCubit {
  final checks = <String>[];
  final replies = <Completer<ProfileViewResult>>[];
  final recovered = <String?>[];

  void show(List<FeedProfile> profiles) => emit(DiscoveryFeedState(
      status: FeedStatus.loaded, profiles: profiles, hasMore: false));

  @override
  Future<ProfileViewResult> recordProfileView(String viewedUserId) {
    checks.add(viewedUserId);
    final reply = Completer<ProfileViewResult>();
    replies.add(reply);
    return reply.future;
  }

  @override
  Future<bool> trackCard(String id, {String action = 'seen'}) async => true;

  @override
  Future<void> recoverPublicPhotos({String? openedId}) async {
    recovered.add(openedId);
  }
}

class _Blocks extends BlockReportCubit {
  void hide(String id) => emit(state.copyWith(hiddenProfileIds: {id}));
}

class _Routes extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) pushes++;
  }
}

Future<(_Feed, _Routes)> _discover(WidgetTester tester,
    {ValueNotifier<bool>? active,
    Locale? locale,
    SilarahThemeMode? theme,
    Size size = const Size(424, 899),
    double scale = 1}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  if (theme != null) {
    addTearDown(() => AppColors.activate(SilarahThemeMode.ivoryEmerald));
  }
  final feed = _Feed()..show([_first]);
  final routes = _Routes();
  await tester.pumpWidget(MultiBlocProvider(
    providers: [
      BlocProvider<DiscoveryFeedCubit>(create: (_) => feed),
      BlocProvider(create: (_) => AccountStandingCubit()),
      BlocProvider(create: (_) => AuthCubit()),
      BlocProvider<BlockReportCubit>(create: (_) => _Blocks()),
      BlocProvider(create: (_) => InterestsCubit()),
      BlocProvider(create: (_) => NotificationsCubit()),
      BlocProvider(create: (_) => SubscriptionCubit()),
    ],
    child: MaterialApp(
      locale: locale,
      theme: theme == null ? null : AppTheme.forMode(theme),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      navigatorObservers: [routes],
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: active == null
            ? const DiscoveryFeedScreen()
            : ValueListenableBuilder<bool>(
                valueListenable: active,
                builder: (_, enabled, child) =>
                    TickerMode(enabled: enabled, child: child!),
                child: const DiscoveryFeedScreen(),
              ),
      ),
    ),
  ));
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.pumpAndSettle();
  return (feed, routes);
}

void main() {
  final card = find.byType(SilarahProfileCard);
  final detail = find.byType(ProfileDetailScreen, skipOffstage: false);
  Future<void> tapCard(WidgetTester tester) =>
      tester.tapAt(tester.getCenter(card));

  for (final locale in AppLocalizations.supportedLocales) {
    for (final (mode, size, scale) in [
      (SilarahThemeMode.oled, const Size(424, 800), 1.0),
      (SilarahThemeMode.ivoryEmerald, const Size(320, 560), 1.0),
      (SilarahThemeMode.roseMarigold, const Size(360, 720), 1.3),
    ]) {
      testWidgets(
          'Discover suggestion fits above photo in $locale ${mode.name}',
          (tester) async {
        final (feed, _) = await _discover(tester,
            locale: locale, theme: mode, size: size, scale: scale);
        final frame = find.byKey(const Key('discovery_profile_card_frame'));
        final list = find.byKey(const Key('discovery-list'));
        final label = find.text(
            AppLocalizations.of(tester.element(card)).discovery_wildcard_label);
        expect(label, findsNothing);
        final normalTop = tester.getTopLeft(frame).dy;
        feed.show([
          FeedProfile(
            profile: _first.profile.copyWith(photoCount: 3),
            isWildCard: true,
            lastActiveAt: DateTime.now(),
          )
        ]);
        await tester.pumpAndSettle();
        expect(label, findsOneWidget);
        final badge = tester
            .getRect(find.byKey(const ValueKey('discovery-suggestion-label')));
        final viewport = tester.getRect(list);
        expect(badge.top, greaterThanOrEqualTo(viewport.top));
        expect(badge.left, greaterThanOrEqualTo(viewport.left));
        expect(badge.right, lessThanOrEqualTo(viewport.right));
        expect(badge.bottom, lessThan(tester.getTopLeft(frame).dy));
        expect(
            tester.getBottomLeft(frame).dy, lessThanOrEqualTo(viewport.bottom));
        feed.show([_first]);
        await tester.pumpAndSettle();
        expect(label, findsNothing);
        expect(tester.getTopLeft(frame).dy, normalTop);
      });
    }
  }

  for (final taps in [1, 2, 5]) {
    testWidgets('Discover profile opens once for $taps taps and one Back',
        (tester) async {
      final (feed, routes) = await _discover(tester);
      for (var i = 0; i < taps; i++) {
        await tapCard(tester);
        await tester.pump(const Duration(milliseconds: 120));
      }
      for (final reply in feed.replies) {
        reply.complete(ProfileViewResult.allowed);
      }
      await tester.pumpAndSettle();
      expect(routes.pushes, 1);
      expect(feed.checks, [_first.profile.id]);
      expect(detail, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(detail, findsNothing);
      expect(card, findsOneWidget);
      expect(feed.recovered, [_first.profile.id]);

      await tapCard(tester);
      expect(feed.replies, hasLength(2));
      feed.replies.last.complete(ProfileViewResult.allowed);
      await tester.pumpAndSettle();
      expect(routes.pushes, 2);
      expect(detail, findsOneWidget);
    });
  }

  testWidgets('slow or denied access stays single and allows a retry',
      (tester) async {
    final (feed, routes) = await _discover(tester);
    await tapCard(tester);
    await tester.pump(const Duration(seconds: 3));
    await tapCard(tester);
    expect(feed.replies, hasLength(1));
    feed.replies.single.complete(ProfileViewResult.unavailable);
    await tester.pumpAndSettle();
    expect(routes.pushes, 0);
    expect(find.byType(SnackBar), findsOneWidget);
    await tapCard(tester);
    feed.replies.last.complete(ProfileViewResult.allowed);
    await tester.pumpAndSettle();
    expect(routes.pushes, 1);
    expect(detail, findsOneWidget);
  });

  testWidgets('a covered Discover cannot open a late profile over a new route',
      (tester) async {
    final (feed, routes) = await _discover(tester);
    await tapCard(tester);
    unawaited(routes.navigator!.push<void>(MaterialPageRoute(
        builder: (_) => const Scaffold(body: Text('Other')))));
    feed.replies.single.complete(ProfileViewResult.allowed);
    await tester.pumpAndSettle();
    expect(routes.pushes, 1);
    expect(find.text('Other'), findsOneWidget);
    expect(detail, findsNothing);
  });

  testWidgets('leaving Discover and returning cancels a pending tap',
      (tester) async {
    final active = ValueNotifier(true);
    addTearDown(active.dispose);
    final (feed, routes) = await _discover(tester, active: active);
    await tapCard(tester);
    active.value = false;
    await tester.pump();
    active.value = true;
    await tester.pump();
    await tapCard(tester);
    expect(feed.replies, hasLength(2));
    feed.replies.first.complete(ProfileViewResult.allowed);
    // The second authorization check is still in progress.
    await tester.pump(const Duration(milliseconds: 300));
    expect(routes.pushes, 0);
    await tapCard(tester);
    expect(feed.replies, hasLength(2));
    feed.replies.last.complete(ProfileViewResult.allowed);
    await tester.pumpAndSettle();
    expect(routes.pushes, 1);
  });

  testWidgets('a removed card cannot override a newer profile selection',
      (tester) async {
    final (feed, routes) = await _discover(tester);
    await tapCard(tester);
    feed.show([_second]);
    await tester.pumpAndSettle();
    await tapCard(tester);
    expect(feed.checks, [_first.profile.id, _second.profile.id]);
    feed.replies.last.complete(ProfileViewResult.allowed);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    feed.replies.first.complete(ProfileViewResult.allowed);
    await tester.pumpAndSettle();
    expect(routes.pushes, 1);
    expect(feed.recovered, [_second.profile.id]);
    expect(detail, findsNothing);
  });

  testWidgets(
      'two compact rows can be opened independently without a stale response taking over',
      (tester) async {
    final (feed, routes) = await _discover(tester);
    feed.show([_first, _second]);
    await tester.pumpAndSettle();
    expect(card, findsNWidgets(2));
    expect(tester.getBottomLeft(card.at(1)).dy, lessThan(899));
    await tester.tap(card.first);
    await tester.pump();
    await tester.tap(card.at(1));
    expect(feed.checks, [_first.profile.id, _second.profile.id]);
    feed.replies.first.complete(ProfileViewResult.allowed);
    await tester.pump();
    expect(routes.pushes, 0);
    feed.replies.last.complete(ProfileViewResult.allowed);
    await tester.pumpAndSettle();
    expect(routes.pushes, 1);
    expect(tester.widget<ProfileDetailScreen>(detail).profile.id,
        _second.profile.id);
  });

  testWidgets('scrolling the list cancels a delayed open', (tester) async {
    final (feed, routes) = await _discover(tester, size: const Size(340, 445));
    feed.show([_first, _second]);
    await tester.pumpAndSettle();
    await tester.tap(card.first);
    await tester.drag(card.first, const Offset(0, -180));
    await tester.pumpAndSettle();
    feed.replies.single.complete(ProfileViewResult.allowed);
    await tester.pumpAndSettle();
    expect(routes.pushes, 0);
    expect(detail, findsNothing);
  });

  testWidgets('a block during the access check prevents navigation',
      (tester) async {
    final (feed, routes) = await _discover(tester);
    await tapCard(tester);
    final blocks = tester.element(card).read<BlockReportCubit>() as _Blocks;
    blocks.hide(_first.profile.id);
    feed.replies.single.complete(ProfileViewResult.allowed);
    await tester.pumpAndSettle();
    expect(routes.pushes, 0);
    expect(detail, findsNothing);
    expect(card, findsNothing);
  });
}
