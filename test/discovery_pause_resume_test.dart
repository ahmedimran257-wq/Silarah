import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/cubits/account_standing/account_standing_state.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_cubit.dart';
import 'package:silarah/core/cubits/discovery/discovery_feed_state.dart';
import 'package:silarah/core/models/discovery_profile.dart';

class _RecordingFeed extends DiscoveryFeedCubit {
  int loads = 0;
  bool forced = false;

  void seed(DiscoveryFeedState state) => emit(state);

  @override
  Future<void> loadInitial({bool force = false}) async {
    loads++;
    forced = force;
  }
}

void main() {
  test('manual pause blocks browsing independently of moderation', () {
    for (final kind in AccountStandingKind.values) {
      for (final hasPhoto in [false, true]) {
        final standing = AccountStandingState(
          kind: kind,
          hasPublishedPhoto: hasPhoto,
        );
        expect(
          standing.blocksDiscovery,
          kind != AccountStandingKind.unavailable &&
              !(kind == AccountStandingKind.active && hasPhoto),
          reason: '$kind with photo $hasPhoto',
        );
        if (kind == AccountStandingKind.paused) {
          expect(standing.isRestricted, isFalse);
        }
      }
    }
  });

  test('pause drops cached cards and resume reloads the same search and quota',
      () async {
    final feed = _RecordingFeed();
    addTearDown(feed.close);
    const filter = DiscoveryFilter(stateName: 'Telangana');
    feed.seed(const DiscoveryFeedState(
      status: FeedStatus.loaded,
      profiles: [
        FeedProfile(
          profile: DiscoveryProfile(
            firstName: 'Fixture',
            lastNameInitial: 'A',
            age: 30,
            cityName: 'Hyderabad',
          ),
        ),
      ],
      activeFilter: filter,
      lane: DiscoveryLane.revisit,
    ));
    feed.discardViewerCards();
    expect(feed.state.profiles, isEmpty);
    expect(feed.state.hasMore, isFalse);
    expect(feed.state.lane, DiscoveryLane.revisit);
    expect(feed.state.activeFilter, filter);
    expect(feed.loads, 0);
    await feed.refreshAfterViewerPublication();
    expect(feed.loads, 1);
    expect(feed.forced, isTrue);
    expect(feed.state.activeFilter, filter);
  });

  test('resuming after a paused cold start retries a profile-not-ready error',
      () async {
    final feed = _RecordingFeed();
    addTearDown(feed.close);
    feed.seed(const DiscoveryFeedState(
      status: FeedStatus.error,
      failureKind: DiscoveryFailureKind.profileNotReady,
    ));
    await feed.refreshAfterViewerPublication();
    expect(feed.loads, 1);
    expect(feed.forced, isTrue);
  });
}
