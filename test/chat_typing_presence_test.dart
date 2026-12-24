import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:silarah/core/cubits/interests/interests_cubit.dart';
import 'package:silarah/core/cubits/interests/interests_state.dart';
import 'package:silarah/features/home/screens/interests_screen.dart';
import 'package:silarah/core/cubits/chat/chat_cubit.dart';
import 'package:silarah/core/cubits/chat/chat_state.dart';
import 'package:silarah/core/models/discovery_profile.dart';
import 'package:silarah/core/widgets/cards/silarah_profile_card.dart';
import 'package:silarah/features/home/screens/chat_navigation.dart';
import 'package:silarah/core/widgets/loaders/silarah_blur_image.dart';
import 'package:silarah/features/home/screens/chat_screen.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';

class _RecordingNavigatorObserver extends NavigatorObserver {
  final List<Route<dynamic>> pushes = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes.add(route);
    super.didPush(route, previousRoute);
  }
}

class _TestChatCubit extends ChatCubit {
  Future<ChatAccessDecision>? accessResult;
  int accessChecks = 0;
  final activatedConversations = <String>[];
  int olderPageRequests = 0;

  @override
  Future<ChatAccessDecision> checkChatAccess(String matchId) async {
    accessChecks++;
    if (accessResult != null) return accessResult!;
    return const ChatAccessDecision(ChatAccessReason.allowed);
  }

  @override
  Future<void> loadConversations({
    bool showLoading = true,
    bool force = false,
  }) async {}

  @override
  Future<void> loadMessages(String conversationId,
      {bool older = false, bool activate = false}) async {
    if (activate) activatedConversations.add(conversationId);
    if (older) olderPageRequests++;
  }

  @override
  Future<void> markRead(String conversationId) async {}

  void seed(ChatState next) => emit(next);
}

const _conversationId = '00000000-0000-0000-0000-000000000123';

const _conversation = Conversation(
  id: _conversationId,
  matchName: 'Amina',
  matchLastInitial: 'Khan',
  messages: [],
  otherUserId: '00000000-0000-0000-0000-000000000456',
  photoUrl: 'https://example.test/avatar.webp',
);

ChatMessage _row(int i) => ChatMessage(
      id: 'm$i',
      sentAt: DateTime.utc(2026, 1, 1).add(Duration(minutes: i)),
      isMe: i.isOdd,
      text: i % 5 == 0 ? 'Line one\nLine two\nLine three' : 'Message $i',
    );

ChatState _thread(List<ChatMessage> rows, {bool typing = false}) => ChatState(
      conversations: [_conversation.copyWith(messages: rows)],
      typingConversationIds: typing ? {_conversationId} : {},
    );

Future<_TestChatCubit> _openThread(WidgetTester tester,
    {int count = 32, Locale locale = const Locale('en')}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(424, 899);
  addTearDown(tester.view.reset);
  final cubit = _TestChatCubit()..seed(_thread(List.generate(count, _row)));
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await cubit.close();
  });
  await tester.pumpWidget(BlocProvider<ChatCubit>.value(
    value: cubit,
    child: MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const ChatScreen(conversationId: _conversationId),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
  return cubit;
}

Finder _bubble(int i) => find.byKey(ValueKey('message_m$i'));
ScrollPosition _position(WidgetTester tester) =>
    tester.widget<ListView>(find.byType(ListView)).controller!.position;

void _expectLatest(WidgetTester tester, int i) {
  final panel = tester.getRect(find.byType(ListView));
  final input = tester.getRect(find.byType(TextField));
  expect(panel.bottom, lessThanOrEqualTo(input.top));
  expect(
      input.bottom,
      lessThanOrEqualTo(
          tester.view.physicalSize.height - tester.view.viewInsets.bottom));
  expect(_bubble(i), findsOneWidget);
  final newest = tester.getRect(_bubble(i));
  expect(newest.bottom, lessThanOrEqualTo(panel.bottom + 0.1));
  expect(newest.top, greaterThanOrEqualTo(panel.top - 0.1));
  if (i > 0) {
    expect(tester.getRect(_bubble(i - 1)).bottom,
        lessThanOrEqualTo(newest.top + 0.1));
  }
}

const _profile = DiscoveryProfile(
  id: '00000000-0000-0000-0000-000000000456',
  firstName: 'Amina',
  lastNameInitial: 'K',
  age: 29,
  cityName: 'Hyderabad',
);

const _action = Key('discovery_interest_action');

Future<(_TestChatCubit, _RecordingNavigatorObserver)> _discover(
    WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(424, 899);
  addTearDown(tester.view.reset);
  final cubit = _TestChatCubit()..seed(_thread([_row(0)]));
  final observer = _RecordingNavigatorObserver();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await cubit.close();
  });
  await tester.pumpWidget(BlocProvider<ChatCubit>.value(
    value: cubit,
    child: MaterialApp(
      navigatorObservers: [observer],
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
          body: Builder(
              builder: (context) => SilarahProfileCard(
                    displayName: _profile.firstName,
                    age: _profile.age,
                    cityName: _profile.cityName,
                    interestActionLabel: 'Open Chat',
                    onTap: () => fail('Open Chat also opened the profile'),
                    onSendInterest: () => openChatForProfile(context, _profile),
                  ))),
    ),
  ));
  await tester.pump();
  return (cubit, observer);
}

class _TestInterests extends InterestsCubit {
  void seed(
      {required bool active, InterestStatus status = InterestStatus.accepted}) {
    final entry = InterestEntry(
        id: 'interest-1',
        profile: _profile,
        timeAgo: '2h',
        createdAt: DateTime.now(),
        sentAt: DateTime.now(),
        status: status);
    emit(InterestsState(
        sent: [entry],
        received: [entry],
        dailyLimit: 10,
        interestsSentToday: 1,
        matches: active ? [entry] : []));
  }
}

Future<(_TestInterests, _TestChatCubit)> _sent(WidgetTester tester,
    {bool active = true,
    InterestStatus status = InterestStatus.accepted,
    Locale locale = const Locale('en'),
    double scale = 1}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 800);
  addTearDown(tester.view.reset);
  final interests = _TestInterests()..seed(active: active, status: status);
  final chat = _TestChatCubit()..seed(_thread([_row(0)]));
  final router = GoRouter(routes: [
    GoRoute(
        path: '/', builder: (_, __) => const Scaffold(body: InterestsScreen())),
    GoRoute(
        path: '/profile/:id',
        builder: (_, state) =>
            Scaffold(body: Text(state.pathParameters['id']!))),
  ]);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    router.dispose();
    await interests.close();
    await chat.close();
  });
  await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<InterestsCubit>.value(value: interests),
        BlocProvider<ChatCubit>.value(value: chat),
      ],
      child: MaterialApp.router(
          routerConfig: router,
          locale: locale,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales)));
  await tester.pumpAndSettle();
  await tester.tap(find.byType(Tab).last);
  await tester.pumpAndSettle();
  return (interests, chat);
}

void main() {
  testWidgets(
      'Sent opens exactly one profile or one checked chat and returns to Sent',
      (tester) async {
    final (interests, chat) = await _sent(tester);
    final profile = find.textContaining('Amina').hitTestable();
    await tester.tap(profile);
    await tester.tap(profile);
    await tester.pumpAndSettle();
    expect(find.text(_profile.id), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final action = find.byIcon(Icons.chat_bubble_outline_rounded).hitTestable();
    expect(action, findsOneWidget);
    final access = Completer<ChatAccessDecision>();
    chat.accessResult = access.future;
    await tester.tap(action);
    await tester.pump();
    await tester.tap(action);
    await tester.pump();
    expect(chat.accessChecks, 1);
    access.complete(const ChatAccessDecision(ChatAccessReason.allowed));
    await tester.pumpAndSettle();
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(chat.activatedConversations, [_conversationId]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(action, findsOneWidget);
    interests.seed(active: false);
    await tester.pumpAndSettle();
    expect(action, findsNothing);
    expect(profile, findsOneWidget);
  });

  testWidgets('Sent pending opens profile without withdrawing or messaging',
      (tester) async {
    final (_, chat) =
        await _sent(tester, active: false, status: InterestStatus.pending);
    expect(find.byIcon(Icons.chat_bubble_outline_rounded).hitTestable(),
        findsNothing);
    expect(find.text('Withdraw').hitTestable(), findsOneWidget);
    await tester.tap(find.textContaining('Amina').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text(_profile.id), findsOneWidget);
    expect(chat.accessChecks, 0);
  });
  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets(
        'Sent actions stay usable with large text in ${locale.languageCode}',
        (tester) async {
      await _sent(tester, locale: locale, scale: 1.5);
      expect(find.byIcon(Icons.chat_bubble_outline_rounded).hitTestable(),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final taps in [1, 2, 5]) {
    testWidgets('Discovery Open Chat $taps taps need one Back, then reopen',
        (tester) async {
      final (cubit, observer) = await _discover(tester);
      final access = Completer<ChatAccessDecision>();
      cubit.accessResult = access.future;
      for (var i = 0; i < taps; i++) {
        await tester.tap(find.byKey(_action));
        await tester.pump(const Duration(milliseconds: 140));
      }
      expect(cubit.accessChecks, 1);
      access.complete(const ChatAccessDecision(ChatAccessReason.allowed));
      await tester.pumpAndSettle();
      expect(observer.pushes.length, 2, reason: 'one home plus one chat');
      expect(find.byType(ChatScreen, skipOffstage: false), findsOneWidget);
      expect(cubit.activatedConversations, [_conversationId]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(_action), findsOneWidget);
      expect(find.byType(ChatScreen, skipOffstage: false), findsNothing);
      await tester.tap(find.byKey(_action));
      await tester.pumpAndSettle();
      expect(observer.pushes.length, 3);
      expect(find.byType(ChatScreen), findsOneWidget);
    });
  }

  testWidgets('Discovery does not open behind a newer screen', (tester) async {
    final (cubit, observer) = await _discover(tester);
    final access = Completer<ChatAccessDecision>();
    cubit.accessResult = access.future;
    await tester.tap(find.byKey(_action));
    await tester.pump();
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(nav.push<void>(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Another screen')))));
    await tester.pumpAndSettle();
    access.complete(const ChatAccessDecision(ChatAccessReason.allowed));
    await tester.pumpAndSettle();
    expect(find.text('Another screen'), findsOneWidget);
    expect(observer.pushes.length, 2);
    expect(cubit.activatedConversations, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_action));
    await tester.pumpAndSettle();
    expect(find.byType(ChatScreen), findsOneWidget);
  });

  testWidgets('Discovery guardian refusal stays closed and allows a retry',
      (tester) async {
    final (cubit, observer) = await _discover(tester);
    cubit.accessResult = Future.value(
        const ChatAccessDecision(ChatAccessReason.guardianApprovalRequired));
    await tester.tap(find.byKey(_action));
    await tester.pumpAndSettle();
    expect(find.textContaining('An active Guardian'), findsOneWidget);
    expect(observer.pushes.length, 1);
    expect(cubit.activatedConversations, isEmpty);
    cubit.accessResult = null;
    await tester.tap(find.byKey(_action));
    await tester.pumpAndSettle();
    expect(find.byType(ChatScreen), findsOneWidget);
  });

  testWidgets('An inbox row tapped twice opens one conversation',
      (tester) async {
    final (cubit, observer) = await _discover(tester);
    final access = Completer<ChatAccessDecision>();
    cubit.accessResult = access.future;
    final context = tester.element(find.byKey(_action));
    unawaited(openChatById(context, _conversationId));
    unawaited(openChatById(context, _conversationId));
    await tester.pump();
    expect(cubit.accessChecks, 1);
    access.complete(const ChatAccessDecision(ChatAccessReason.allowed));
    await tester.pumpAndSettle();
    expect(observer.pushes.length, 2);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(_action), findsOneWidget);
  });

  testWidgets('latest bubble follows each frame of the OnePlus keyboard',
      (tester) async {
    final cubit = await _openThread(tester);
    _expectLatest(tester, 31);
    await tester.showKeyboard(find.byType(TextField));
    for (final h in <double>[40, 122, 230, 323, 390, 320, 160, 0, 323]) {
      tester.view.viewInsets = FakeViewPadding(bottom: h);
      await tester.pump(const Duration(milliseconds: 16));
      _expectLatest(tester, 31);
    }
    expect(cubit.olderPageRequests, 0);
  });

  testWidgets(
      'multiline drafts and typing presence keep the last reply visible',
      (tester) async {
    final cubit = await _openThread(tester, locale: const Locale('ur'));
    await tester.showKeyboard(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 323);
    await tester.pump();
    const draft = 'one\ntwo\nthree\nfour\nfive\nsix\nseven';
    await tester.enterText(find.byType(TextField), draft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    _expectLatest(tester, 31);
    for (final typing in [true, false]) {
      cubit.seed(_thread(List.generate(33, _row), typing: typing));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      _expectLatest(tester, 32);
    }
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        draft);
  });

  testWidgets(
      'expanding the viewport does not send a history reader to the end',
      (tester) async {
    await _openThread(tester, count: 60);
    await tester.drag(find.byType(ListView), const Offset(0, 625));
    await tester.pumpAndSettle();
    final scroll = _position(tester);
    final pixels = scroll.pixels;
    for (final h in <double>[323, 0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: h);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(scroll.pixels, closeTo(pixels, 0.1));
      expect(_bubble(59), findsNothing);
    }
  });

  testWidgets(
      'prepending history keeps the visible bubble when the last message is mine',
      (tester) async {
    final cubit = await _openThread(tester);
    final pos = _position(tester);
    for (var i = 0; i < 4 && !tester.any(_bubble(0)); i++) {
      pos.jumpTo(pos.maxScrollExtent);
      await tester.pump();
    }
    pos.jumpTo(pos.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(cubit.olderPageRequests, greaterThan(0));
    final top = tester.getTopLeft(_bubble(1)).dy;
    cubit.seed(_thread(List.generate(62, (i) => _row(i - 30))));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_bubble(1)).dy, closeTo(top, 0.1));
    expect(_bubble(31), findsNothing);
  });

  testWidgets(
      'a short chat stays above the keyboard and keeps chronological order',
      (tester) async {
    await _openThread(tester, count: 2);
    final initial = tester.getBottomLeft(_bubble(1)).dy;
    await tester.showKeyboard(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 323);
    await tester.pump();
    _expectLatest(tester, 1);
    expect(tester.getBottomLeft(_bubble(1)).dy, closeTo(initial - 323, 0.1));
    tester.view.resetViewInsets();
    await tester.pump();
    expect(tester.getBottomLeft(_bubble(1)).dy, closeTo(initial, 0.1));
  });

  testWidgets('late authorization cannot reactivate a disposed chat',
      (tester) async {
    final result = Completer<ChatAccessDecision>();
    final cubit = _TestChatCubit()..accessResult = result.future;
    cubit.seed(const ChatState(conversations: [_conversation]));
    await tester.pumpWidget(BlocProvider<ChatCubit>.value(
      value: cubit,
      child:
          const MaterialApp(home: ChatScreen(conversationId: _conversationId)),
    ));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    result.complete(const ChatAccessDecision(ChatAccessReason.allowed));
    await tester.pump();
    expect(cubit.activatedConversations, isEmpty);
    expect(tester.takeException(), isNull);
    await cubit.close();
  });

  test('typing presence is transient state and scoped by conversation', () {
    const state = ChatState(
      conversations: [_conversation],
      typingConversationIds: {_conversationId},
    );

    expect(state.isUserTyping(_conversationId), isTrue);
    expect(
      state.isUserTyping('00000000-0000-0000-0000-000000000999'),
      isFalse,
    );
    expect(const ChatState().typingConversationIds, isEmpty);
  });

  testWidgets('live typing status appears and clears without stale UI',
      (tester) async {
    final cubit = _TestChatCubit();
    cubit.seed(const ChatState(conversations: [_conversation]));

    await tester.pumpWidget(
      BlocProvider<ChatCubit>.value(
        value: cubit,
        child: const MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: ChatScreen(conversationId: _conversationId),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Amina Khan'), findsOneWidget);
    expect(find.text('Private conversation'), findsOneWidget);
    expect(find.byType(SilarahBlurImage), findsOneWidget);

    cubit.seed(const ChatState(
      conversations: [_conversation],
      typingConversationIds: {_conversationId},
    ));
    expect(cubit.state.isUserTyping(_conversationId), isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(cubit.state.isUserTyping(_conversationId), isTrue);
    expect(find.text('Amina is typing'), findsNWidgets(2));

    cubit.seed(const ChatState(conversations: [_conversation]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.text('Amina is typing'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await cubit.close();
  });

  testWidgets('chat header opens the other member profile', (tester) async {
    final cubit = _TestChatCubit();
    final observer = _RecordingNavigatorObserver();
    cubit.seed(const ChatState(conversations: [_conversation]));

    await tester.pumpWidget(
      BlocProvider<ChatCubit>.value(
        value: cubit,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          navigatorObservers: [observer],
          home: const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: ChatScreen(conversationId: _conversationId),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(observer.pushes.length, 1);
    await tester.tap(find.text('Amina Khan'));
    await tester.pump();

    expect(observer.pushes.length, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await cubit.close();
  });
}
