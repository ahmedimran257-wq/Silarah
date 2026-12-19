import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_cubit.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_state.dart';
import 'package:silarah/core/models/discovery_profile.dart';
import 'package:silarah/core/services/profile_photo_service.dart';
import 'package:silarah/features/calls/call_api.dart';
import 'package:silarah/features/calls/call_log_controller.dart';
import 'package:silarah/features/home/widgets/gallery_photo_retry.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import 'package:silarah/l10n/ui_copy.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _PhotoFeed extends DiscoveryFeedCubit {
  final requests = <List<String>>[];
  late Future<Map<String, String>> Function(List<String>) sign;

  void seed() {
    const ids = ['missing', 'private', 'none', 'loaded', 'denied'];
    emit(DiscoveryFeedState(
      status: FeedStatus.loaded,
      activeFilter: const DiscoveryFilter(stateName: 'Telangana'),
      lane: DiscoveryLane.revisit,
      profiles: [
        for (final id in ids)
          FeedProfile(
            isWildCard: true,
            profile: DiscoveryProfile(
              id: id,
              firstName: 'Fixture',
              lastNameInitial: 'A',
              age: 29,
              cityName: 'Hyderabad',
              isPhotoPrivate: id == 'private',
              photoUrl: id == 'loaded' ? 'keep' : null,
              photoCount: id == 'none' ? 0 : 1,
            ),
          ),
      ],
    ));
    deferPhotoReads(ids);
  }

  @override
  Future<Map<String, String>> signFeedPhotos(
    List<String> ids,
    void Function(List<String>) onBatchUnavailable,
  ) {
    requests.add(ids);
    return sign(ids);
  }
}

void main() {
  test('return from a recovered gallery repairs only its public card',
      () async {
    final feed = _PhotoFeed()..seed();
    addTearDown(feed.close);
    feed.sign = (_) async => {'missing': 'recovered', 'private': 'ignore'};
    await feed.recoverPublicPhotos(openedId: 'missing');
    await feed.recoverPublicPhotos(openedId: 'missing');
    expect(feed.requests.single, ['missing']);
    expect(feed.state.profiles.first.profile.photoUrl, 'recovered');
    expect(feed.state.profiles.first.isWildCard, isTrue);
    expect(feed.state.profiles[1].profile.photoUrl, isNull);
    expect(feed.state.profiles[1].profile.isPhotoPrivate, isTrue);
    expect(feed.state.profiles[3].profile.photoUrl, 'keep');
    expect(feed.state.lane, DiscoveryLane.revisit);
    expect(feed.state.activeFilter.stateName, 'Telangana');
  });

  test('only a transport error is retried, never an authorized empty result',
      () async {
    final feed = _PhotoFeed()..seed();
    addTearDown(feed.close);
    feed.sign = (_) async => throw StateError('unreachable');
    await feed.recoverPublicPhotos();
    feed.sign = (_) async => {};
    await feed.recoverPublicPhotos();
    await feed.recoverPublicPhotos();
    expect(feed.requests, [
      ['missing', 'denied'],
      ['missing', 'denied']
    ]);
  });

  test('a late photo cannot restore paused cards or duplicate a pending read',
      () async {
    final feed = _PhotoFeed()..seed();
    addTearDown(feed.close);
    final pending = Completer<Map<String, String>>();
    feed.sign = (_) => pending.future;
    final first = feed.recoverPublicPhotos();
    await feed.recoverPublicPhotos();
    feed.discardViewerCards();
    pending.complete({'missing': 'late'});
    await first;
    expect(feed.requests, hasLength(1));
    expect(feed.state.profiles, isEmpty);
  });

  test('missing and private avatars stay quiet until a later refresh',
      () async {
    var now = DateTime.utc(2026);
    var approved = false;
    final requests = <List<String>>[];
    final log = CallLogController(
      now: () => now,
      photos: (ids) async {
        requests.add(ids);
        return {
          if (approved) 'private': 'allowed',
          'missing': '',
          'unrelated': 'ignore',
        };
      },
    );
    addTearDown(log.dispose);
    var changes = 0;
    log.addListener(() => changes++);
    const owners = ['private', 'missing', 'private', ''];
    await log.loadPhotosFor(owners);
    for (int i = 0; i < 12; i++) {
      now = now.add(const Duration(seconds: 20));
      await log.loadPhotosFor(owners);
    }
    expect(requests.single, ['private', 'missing']);
    expect(changes, 0);
    expect(log.photoUrls, isEmpty);
    approved = true;
    now = now.add(const Duration(minutes: 1));
    await log.loadPhotosFor(owners);
    expect(log.photoUrls, {'private': 'allowed'});
    expect(changes, 1);
    expect(requests, hasLength(2));
  });

  test('overlapping rows share a lookup and report only new photos', () async {
    final wait = Completer<Map<String, String>>();
    final requests = <List<String>>[];
    final log = CallLogController(photos: (ids) async {
      requests.add(ids);
      if (ids.contains('a')) return wait.future;
      return {'c': 'third'};
    });
    addTearDown(log.dispose);
    var changes = 0;
    log.addListener(() => changes++);
    final first = log.loadPhotosFor(['a', 'b']);
    final second = log.loadPhotosFor(['b', 'c']);
    wait.complete({'a': 'first', 'b': 'second'});
    await Future.wait([first, second]);
    await log.loadPhotosFor(['a', 'b', 'c']);
    expect(requests, [
      ['a', 'b'],
      ['c']
    ]);
    expect(log.photoUrls, {'a': 'first', 'b': 'second', 'c': 'third'});
    expect(changes, 2);
  });

  test('long histories respect the signing limit and skip hidden members',
      () async {
    final batches = <List<String>>[];
    final log = CallLogController(
      api: CallApi(
        invoke: (_) async => const {},
        rpc: (_, __) async => [
          for (int i = 0; i < 53; i++)
            {
              'request_id': 'row-$i',
              'created_at': '2026-12-12T10:00:00Z',
              'other_user_id': 'peer-$i',
              'member_unavailable': i == 1,
              'direction': 'incoming',
              'outcome': 'answered',
            }
        ],
      ),
      photos: (ids) async {
        batches.add(ids);
        return const {};
      },
    );
    addTearDown(log.dispose);
    await log.load();
    expect(batches.map((b) => b.length), [50, 2]);
    expect(batches.expand((b) => b), isNot(contains('peer-1')));
  });

  test(
      'transient errors recover and late responses cannot change a disposed tab',
      () async {
    var now = DateTime.utc(2026);
    int requests = 0;
    final result = Completer<Map<String, String>>();
    final log = CallLogController(
      now: () => now,
      photos: (_) async {
        if (++requests == 1) throw StateError('offline');
        if (requests == 2) return {'peer': 'restored'};
        return result.future;
      },
    );
    await log.loadPhotosFor(['peer']);
    await log.loadPhotosFor(['peer']);
    expect(requests, 1);
    now = now.add(const Duration(seconds: 31));
    await log.loadPhotosFor(['peer']);
    expect(log.photoUrls['peer'], 'restored');
    final pending = log.loadPhotosFor(['late']);
    log.dispose();
    result.complete({'late': 'ignored'});
    await pending;
    expect(log.photoUrls, isNot(contains('late')));
  });

  for (final throws in [true, false]) {
    test('429 stops all further reads for only that viewer (throws=$throws)',
        () async {
      var now = DateTime.utc(2026);
      final gate = PhotoReadGate(now: () => now);
      int requests = 0;
      Future<FunctionResponse> limited() async {
        requests++;
        if (throws) throw const FunctionException(status: 429);
        return FunctionResponse(status: 429);
      }

      Future<FunctionResponse> ok() async {
        requests++;
        return FunctionResponse(status: 200);
      }

      final limitedError = isA<PhotoReadLimited>().having(
          (e) => e.retryAt, 'retry time', now.add(const Duration(minutes: 1)));
      await expectLater(gate.run('viewer', limited), throwsA(limitedError));
      now = now.add(const Duration(seconds: 59));
      await expectLater(gate.run('viewer', ok), throwsA(limitedError));
      expect(requests, 1);
      expect((await gate.run('other', ok)).status, 200);
      now = now.add(const Duration(seconds: 1));
      expect((await gate.run('viewer', ok)).status, 200);
      expect(requests, 3);
    });
  }

  test('an authorization error never starts a rate-limit delay', () async {
    final gate = PhotoReadGate();
    await expectLater(
        gate.run(
            'viewer', () async => throw const FunctionException(status: 403)),
        throwsA(isA<FunctionException>()));
    final response =
        await gate.run('viewer', () async => FunctionResponse(status: 200));
    expect(response.status, 200);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets(
        'gallery waits for a tap after cooldown in ${locale.languageCode}',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var requests = 0;
      final until = DateTime.now().add(const Duration(minutes: 1));
      await tester.pumpWidget(MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
            body: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: SizedBox(
              height: 300,
              child: GalleryPhotoRetry(
                retryAt: until,
                onRetry: () => requests++,
                fullscreen: locale.languageCode == 'ur',
              )),
        )),
      ));
      await tester.pump();
      final context = tester.element(find.byType(GalleryPhotoRetry));
      final copy = AppLocalizations.of(context).photoReadTemporarilyLimited;
      expect(find.text(copy), findsOneWidget);
      if (locale.languageCode != 'en') {
        expect(copy, isNot(contains('Photo requests')));
      }
      final retry = find.text(context.uiCopy('Reload photo'));
      expect(retry, findsNothing);
      await tester.pump(const Duration(seconds: 61));
      expect(requests, 0);
      await tester.tap(retry);
      expect(requests, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
