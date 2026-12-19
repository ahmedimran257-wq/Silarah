// SILARAH — Discovery Feed Cubit (Step 6 — Filter-aware)
//
//   • Cursor-based pagination — no offset drift, no duplicates
//   • Every 10th profile: "Someone you might connect with"
//   • Fresh, revisited and dismissed cards share the same filters and visibility checks.
//   • Sect / Deen / Age / Verified / FamilyType filters applied by Supabase
//
// The active search belongs to this session. Named presets are stored separately.
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../../models/discovery_profile.dart';
import '../../data/education_levels.dart';
import '../../services/my_account_snapshot.dart';
import '../../services/supabase_service.dart';
import '../../utils/perf_log.dart';
import '../../services/location_service.dart';
import '../../services/profile_photo_service.dart';
import '../../services/connectivity_service.dart';
import '../../utils/silarah_compute.dart';
import 'discovery_feed_state.dart';

enum ProfileViewResult { allowed, unavailable }

List<DiscoveryProfile> unseenPageEntries(
  Iterable<DiscoveryProfile> incoming,
  Iterable<String> existing,
) {
  final ids = existing.toSet();
  return incoming.where((profile) => ids.add(profile.id)).toList();
}

class DiscoveryFeedCubit extends Cubit<DiscoveryFeedState> {
  DiscoveryFeedCubit() : super(const DiscoveryFeedState());

  // Each page otherwise repeats the database ranking and three bounded
  // enrichment calls. Twenty cards materially lowers requests per viewed
  // profile while staying below every batch RPC's 50-ID safety cap.
  static const _batchSize = 20;
  final Set<String> _updated = {};
  final Set<String> _earlier = {};
  bool isEarlier(String id) => _earlier.contains(id);
  bool _caughtUp = false;
  bool isUpdated(String id) => _updated.contains(id);

  Future<void> switchLane(DiscoveryLane lane) async {
    if (isClosed) return;
    if (lane != state.lane) {
      _nextRequestVersion();
      _resetCursors();
      emit(state.copyWith(
          status: FeedStatus.loading,
          lane: lane,
          profiles: const [],
          caughtUp: false,
          clearFailure: true));
    }
    await loadInitial(force: true);
  }

  Future<bool> trackCard(String id, {String action = 'seen'}) async {
    final account = SupabaseService.currentUserId;
    if (isClosed || account == null || id.isEmpty) return false;
    final version = _requestVersion;
    try {
      final ok = await SupabaseService.client.rpc('record_discovery_progress',
          params: {'p_target': id, 'p_action': action});
      if (ok != true || isClosed || SupabaseService.currentUserId != account) {
        return false;
      }
      if (action == 'seen') return true;
      if (!_isCurrentRequest(version)) {
        if (state.status == FeedStatus.loaded) await loadInitial(force: true);
        return true;
      }
      // A late response cannot put a removed card back or change another account.
      if ((action == 'restore') != (state.lane == DiscoveryLane.passed)) {
        return true;
      }
      final cards =
          state.profiles.where((card) => card.profile.id != id).toList();
      if (cards.length != state.profiles.length) {
        _nextRequestVersion();
        emit(state.copyWith(
            profiles: cards,
            status: cards.isEmpty ? FeedStatus.empty : FeedStatus.loaded,
            caughtUp: cards.isEmpty && state.lane == DiscoveryLane.fresh));
        if (cards.isEmpty || cards.length <= 2 && state.hasMore) {
          if (cards.isEmpty) {
            await loadInitial(force: true);
          } else {
            await loadMore();
          }
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static const _kFilterKey = 'discovery_active_filter';

  double? _backendCursorScore;
  String? _backendCursorId;
  bool _discoveryLocationPrepared = false;
  int _requestVersion = 0;
  String? _readyViewerId;
  DateTime? _viewerReadyAt;
  String? _loadedRevisionToken;
  String? _pendingRevisionToken;
  DateTime? _lastRevisionCheckAt;
  String? _lastInventoryFingerprint;
  DateTime? _lastInventorySyncAt;
  final _deferredPhotos = <String>{};
  static const _viewerReadinessFreshness = Duration(minutes: 10);
  bool _feedPageAvailable = true;
  static const _revisionCheckFreshness = Duration(seconds: 90);

  /// A fresh session starts with the full launch-market pool. Refreshes reuse
  /// the search the member explicitly selected during this session.
  Future<void> loadInitial({bool force = false}) async {
    if (!force && state.status != FeedStatus.initial) return;
    final requestVersion = _nextRequestVersion();
    emit(state.copyWith(
      status:
          state.profiles.isEmpty ? FeedStatus.loading : FeedStatus.refreshing,
      clearFailure: true,
    ));

    perfMark('discovery: load start');
    try {
      final filter = state.activeFilter;
      if (!_isCurrentRequest(requestVersion)) return;
      final currentUserId = await SupabaseService.currentUserIdOrRefresh();
      if (currentUserId == null) {
        throw StateError('Please sign in to view discovery profiles.');
      }

      final pendingRevision = _pendingRevisionToken;
      _pendingRevisionToken = null;
      _lastRevisionCheckAt = DateTime.now();
      String? revisionAtStart = pendingRevision;
      _resetCursors();
      final profiles = await _getPool(
        filter: filter,
        requestVersion: requestVersion,
        onRevisionToken:
            pendingRevision == null ? (token) => revisionAtStart = token : null,
      );
      if (!_isCurrentRequest(requestVersion)) return;
      perfMark('discovery: ${profiles.length} cards ready');
      final batch = _toFeedProfiles(profiles, offset: 0);
      if (!isClosed) {
        if (revisionAtStart != null) {
          _loadedRevisionToken = revisionAtStart;
        }
        emit(state.copyWith(
          status: batch.isEmpty ? FeedStatus.empty : FeedStatus.loaded,
          profiles: batch,
          hasMore: profiles.length == _batchSize,
          activeFilter: filter,
          caughtUp: _caughtUp,
          clearFailure: true,
        ));
        unawaited(_recordDiscoveryInventory(
          filter,
          hasProfiles: batch.isNotEmpty || _caughtUp,
        ));
      }
    } catch (e) {
      if (_isCurrentRequest(requestVersion)) await _emitDiscoveryError(e);
    }
  }

  void _invalidateViewerReadiness() {
    _readyViewerId = null;
    _viewerReadyAt = null;
    _loadedRevisionToken = null;
    _pendingRevisionToken = null;
    _lastRevisionCheckAt = null;
    _lastInventoryFingerprint = null;
    _lastInventorySyncAt = null;
  }

  /// Cancel in-flight pages and drop cached cards on pause, moderation or
  /// photo removal. The member's chosen filters survive.
  void discardViewerCards() {
    if (isClosed) return;
    _nextRequestVersion();
    _resetCursors();
    _invalidateViewerReadiness();
    emit(state.copyWith(
      status: FeedStatus.empty,
      profiles: const [],
      hasMore: false,
      caughtUp: false,
      clearFailure: true,
    ));
  }

  /// Publication and resume must bypass both the readiness cache and the
  /// short revision-check window, even if the profile was just paused.
  Future<void> refreshAfterViewerPublication() async {
    MyAccountSnapshot.invalidate();
    _invalidateViewerReadiness();
    if (isClosed || state.status == FeedStatus.initial) return;
    await loadInitial(force: true);
  }

  /// Reconciles access and page inventory after the
  /// effective entitlement changes. Subscription state is deliberately not
  /// part of the shared discovery revision token, so a revision-only refresh
  /// would retain the old free/Premium page until another catalog mutation.
  Future<void> refreshForEntitlementChange() async {
    _loadedRevisionToken = null;
    _pendingRevisionToken = null;
    _lastRevisionCheckAt = null;

    if (isClosed || state.status == FeedStatus.initial) return;
    if (state.status == FeedStatus.loading ||
        state.status == FeedStatus.refreshing ||
        state.status == FeedStatus.loadingMore) {
      return;
    }
    await loadInitial(force: true);
  }

  /// Checks a tiny server revision and reloads only when discovery-relevant
  /// catalog or relationship state changed. Repeated tab taps and short
  /// background/resume cycles therefore do not re-query or re-sign the feed.
  Future<void> refreshIfChanged({bool forceCheck = false}) async {
    if (state.status == FeedStatus.initial) {
      await loadInitial();
      return;
    }
    if (state.status == FeedStatus.loading ||
        state.status == FeedStatus.refreshing ||
        state.status == FeedStatus.loadingMore) {
      return;
    }

    final checkedAt = _lastRevisionCheckAt;
    if (!forceCheck &&
        checkedAt != null &&
        DateTime.now().difference(checkedAt) < _revisionCheckFreshness) {
      return;
    }

    _lastRevisionCheckAt = DateTime.now();
    final serverToken = await _readDiscoveryRevisionToken(state.activeFilter);
    if (serverToken == null || isClosed) return;
    if (_loadedRevisionToken == serverToken) {
      if (state.status == FeedStatus.error) {
        await loadInitial(force: true);
      } else {
        if (state.failureKind != null) emit(state.copyWith(clearFailure: true));
        await recoverPublicPhotos();
      }
      return;
    }

    final loadedToken = _loadedRevisionToken;
    if (loadedToken != null &&
        state.profiles.isNotEmpty &&
        _catalogRevisionOf(loadedToken) == _catalogRevisionOf(serverToken)) {
      await _refreshRelationshipContext(serverToken);
      await recoverPublicPhotos();
      return;
    }

    _pendingRevisionToken = serverToken;
    await loadInitial(force: true);
  }

  String _catalogRevisionOf(String token) => token.split(':member=').first;

  /// Load next page (append).
  Future<void> loadMore() async {
    if (state.status == FeedStatus.loadingMore) return;
    if (!state.hasMore) return;

    final requestVersion = _nextRequestVersion();
    final baseProfiles = state.profiles;
    final filter = state.activeFilter;
    emit(state.copyWith(status: FeedStatus.loadingMore));
    try {
      List<DiscoveryProfile> profiles;
      List<DiscoveryProfile> additions;
      do {
        final before = (_backendCursorScore, _backendCursorId);
        profiles =
            await _getPool(filter: filter, requestVersion: requestVersion);
        if (!_isCurrentRequest(requestVersion)) return;
        additions =
            unseenPageEntries(profiles, baseProfiles.map((p) => p.profile.id));
        if (before == (_backendCursorScore, _backendCursorId)) break;
      } while (additions.isEmpty && profiles.length == _batchSize);
      final batch = _toFeedProfiles(additions, offset: baseProfiles.length);
      if (!isClosed) {
        emit(state.copyWith(
          status: FeedStatus.loaded,
          profiles: [...baseProfiles, ...batch],
          hasMore: batch.isNotEmpty && profiles.length == _batchSize,
          clearFailure: true,
        ));
      }
    } catch (e) {
      if (_isCurrentRequest(requestVersion)) {
        await _emitDiscoveryError(e, keepProfiles: true);
      }
    }
  }

  void clear() {
    _nextRequestVersion();
    _resetCursors();
    _discoveryLocationPrepared = false;
    _readyViewerId = null;
    _viewerReadyAt = null;
    _loadedRevisionToken = null;
    _pendingRevisionToken = null;
    _lastRevisionCheckAt = null;
    if (!isClosed) emit(const DiscoveryFeedState());
  }

  /// Apply new filters — resets the feed and reloads from cursor 0.
  Future<void> applyFilter(DiscoveryFilter filter) async {
    final requestVersion = _nextRequestVersion();
    final previousFilter = state.activeFilter;
    try {
      emit(state.copyWith(
        status:
            state.profiles.isEmpty ? FeedStatus.loading : FeedStatus.refreshing,
        activeFilter: filter,
        clearFailure: true,
      ));

      String? revisionAtStart;
      _lastRevisionCheckAt = DateTime.now();
      _resetCursors();
      final profiles = await _getPool(
        filter: filter,
        requestVersion: requestVersion,
        onRevisionToken: (token) => revisionAtStart = token,
      );
      if (!_isCurrentRequest(requestVersion)) return;
      final batch = _toFeedProfiles(profiles, offset: 0);
      if (!isClosed) {
        if (revisionAtStart != null) {
          _loadedRevisionToken = revisionAtStart;
        }
        emit(state.copyWith(
          status: batch.isEmpty ? FeedStatus.empty : FeedStatus.loaded,
          profiles: batch,
          hasMore: profiles.length == _batchSize,
          caughtUp: _caughtUp,
          clearFailure: true,
        ));
        unawaited(_recordDiscoveryInventory(
          filter,
          explicitSearch: true,
          hasProfiles: batch.isNotEmpty || _caughtUp,
        ));
      }
    } catch (e) {
      if (_isCurrentRequest(requestVersion)) {
        await _emitDiscoveryError(e, fallbackFilter: previousFilter);
      }
    }
  }

  Future<void> refreshAfterLocationChange() async {
    _discoveryLocationPrepared = false;
    await loadInitial(force: true);
  }

  /// Clear all filters and reload.
  Future<void> clearFilters() => applyFilter(DiscoveryFilter.empty);

  /// Registers the explicit open or bookmark for existing access checks.
  ///
  Future<ProfileViewResult> recordProfileView(String viewedUserId) async {
    if (!SupabaseService.isInitialized || viewedUserId.isEmpty) {
      return ProfileViewResult.unavailable;
    }
    final currentUserId = await SupabaseService.currentUserIdOrRefresh();
    if (currentUserId == null) return ProfileViewResult.unavailable;

    try {
      final response = await SupabaseService.client.rpc(
        'record_profile_view',
        params: {
          'p_viewed_user_id': viewedUserId,
          'p_notify_owner': false,
        },
      );
      final rows = response as List<dynamic>;
      final row = rows.isNotEmpty
          ? Map<String, dynamic>.from(rows.first as Map)
          : <String, dynamic>{};
      if (row.isEmpty) return ProfileViewResult.unavailable;
      if (isClosed || SupabaseService.currentUserId != currentUserId) {
        return ProfileViewResult.unavailable;
      }
      return row['allowed'] == true
          ? ProfileViewResult.allowed
          : ProfileViewResult.unavailable;
    } catch (e) {
      debugPrint('DiscoveryFeedCubit: failed to record profile view: $e');
      return ProfileViewResult.unavailable;
    }
  }

  /// A new match unlocks "visible after acceptance" photos on the server,
  /// but cards already in the feed were built while they were locked. Fetch
  /// the now-authorised main photo for those members and unlock the card in
  /// place, without reloading the whole feed.
  Future<void> revealPhotosForMatches(Set<String> matchedUserIds) async {
    if (matchedUserIds.isEmpty || isClosed) return;
    final locked = state.profiles
        .where((entry) =>
            matchedUserIds.contains(entry.profile.id) &&
            entry.profile.photoUrl == null &&
            entry.profile.photoCount > 0)
        .map((entry) => entry.profile.id)
        .toSet();
    if (locked.isEmpty) return;
    final revealed = <String, String>{};
    for (final userId in locked) {
      try {
        final url = await ProfilePhotoService.instance.getAuthorizedPhotoUrl(
          ownerUserId: userId,
          forceRefresh: true,
        );
        if (url != null && url.isNotEmpty) revealed[userId] = url;
      } catch (error) {
        debugPrint('DiscoveryFeedCubit: photo reveal skipped: $error');
      }
    }
    if (revealed.isEmpty || isClosed) return;
    emit(state.copyWith(
      profiles: [
        for (final entry in state.profiles)
          revealed.containsKey(entry.profile.id)
              ? FeedProfile(
                  profile: entry.profile.copyWith(
                    photoUrl: revealed[entry.profile.id],
                    isPhotoPrivate: false,
                  ),
                  isWildCard: entry.isWildCard,
                  lastActiveAt: entry.lastActiveAt,
                )
              : entry,
      ],
    ));
  }

  Future<String?> _readDiscoveryRevisionToken(DiscoveryFilter filter) async {
    if (!SupabaseService.isInitialized) return null;
    final currentUserId = await SupabaseService.currentUserIdOrRefresh();
    if (currentUserId == null) return null;
    try {
      final response = await SupabaseService.client.rpc(
        'get_my_discovery_revision',
        params: {'p_filters': _mapFilterToJson(filter)},
      );
      if (response is! List || response.isEmpty) return null;
      final row = Map<String, dynamic>.from(response.first as Map);
      final token = row['revision_token']?.toString();
      return token == null || token.isEmpty ? null : token;
    } catch (e) {
      // Revision invalidation is an optimization. A temporary failure must not
      // make the primary discovery path unavailable.
      debugPrint('DiscoveryFeedCubit: revision check unavailable: $e');
      return null;
    }
  }

  // Clean up active searches written by older app versions at sign-out.
  static Future<void> clearPersistedFilters({String? userId}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kFilterKey);
    if (userId != null && userId.isNotEmpty) {
      await prefs.remove('${_kFilterKey}_$userId');
    }
  }

  void _resetCursors() {
    _updated.clear();
    _earlier.clear();
    _caughtUp = false;
    _backendCursorScore = null;
    _backendCursorId = null;
    _deferredPhotos.clear();
  }

  int _nextRequestVersion() => ++_requestVersion;

  bool _isCurrentRequest(int requestVersion) =>
      !isClosed && requestVersion == _requestVersion;

  List<FeedProfile> _toFeedProfiles(
    List<DiscoveryProfile> profiles, {
    required int offset,
  }) {
    return [
      for (var i = 0; i < profiles.length; i++)
        FeedProfile(
          profile: profiles[i],
          isWildCard: offset + i > 0 && (offset + i + 1) % 10 == 0,
          lastActiveAt: profiles[i].lastActiveAt,
        ),
    ];
  }

  void _updateBackendCursor(List<dynamic> rows) {
    if (rows.isEmpty) return;

    final last = Map<String, dynamic>.from(rows.last as Map);
    final score = (last['rank_score'] as num?)?.toDouble();
    final profileId = last['profile_id'] as String?;
    if (score != null && profileId != null) {
      _backendCursorScore = score;
      _backendCursorId = profileId;
    }
  }

  Map<String, dynamic> savedAlertFilters(DiscoveryFilter f) =>
      _mapFilterToJson(f.isAcrossIndia ? f.acrossIndia() : f);

  Map<String, dynamic> _mapFilterToJson(DiscoveryFilter f) {
    final maxKm = f.effectiveMaxDistanceKm;
    final genderPref = _enumToken(f.genderPref);
    final sect = _enumToken(f.sect);
    final deenLevel = _enumToken(f.deenLevel);
    final familyType = _enumToken(f.familyType);
    final maritalStatus = _maritalStatusToken(f.maritalStatus);
    final hasChildren = _enumToken(f.hasChildren);

    return {
      'location_scope': f.locationScope,
      if (f.stateName != null && f.stateName!.trim().isNotEmpty)
        'state_name': f.stateName!.trim(),
      if (f.cityId != null && f.cityId!.trim().isNotEmpty)
        'city_id': f.cityId!.trim(),
      if (maxKm != null) 'max_distance_km': maxKm,
      if (f.distanceLabel == 'Same City') 'same_city': true,
      if (f.distanceLabel == 'Same State' ||
          f.distanceLabel == 'Same State / Region')
        'same_region': true,
      if (f.distanceLabel == 'Same Country' ||
          f.distanceLabel == 'All India' ||
          f.distanceLabel == 'Anywhere in India')
        'same_country': true,
      if (f.distanceLabel == 'Anywhere') 'anywhere': true,
      if (f.browseCountries != null && f.browseCountries!.isNotEmpty)
        'country_codes': f.browseCountries,
      'diaspora_mode': f.diasporaMode,
      if (f.diasporaCountries != null && f.diasporaCountries!.isNotEmpty)
        'diaspora_countries': f.diasporaCountries,
      if (f.ageMin != null) 'age_min': f.ageMin,
      if (f.ageMax != null) 'age_max': f.ageMax,
      if (f.activeDays != null) 'active_days': f.activeDays,
      if (f.joinedDays != null) 'joined_days': f.joinedDays,
      if (genderPref != null) 'gender_pref': genderPref,
      if (sect != null) 'sect': sect,
      if (deenLevel != null) 'deen_level': deenLevel,
      if (f.trustFilter != null) 'trust_filter': f.trustFilter,
      if (familyType != null) 'family_type': familyType,
      if (maritalStatus != null) 'marital_status': maritalStatus,
      // Marital status is an explicit filter below. A broad Discovery query
      // must remain inclusive; the member's partner preference influences
      // ranking and compatibility rather than silently removing every
      // divorced/widowed profile from inventory.
      if (educationRankFor(f.educationMin) != null)
        'education_min': educationRankFor(f.educationMin),
      if (f.motherTongue != null && f.motherTongue != 'Any')
        'mother_tongue': f.motherTongue,
      if (f.community != null && f.community != 'Any') 'community': f.community,
      if (f.livingExpectation != null && f.livingExpectation != 'Any')
        'living_expectation': f.livingExpectation,
      if (f.quranMemorization != null && f.quranMemorization != 'Any')
        'quran_memorization': f.quranMemorization,
      if (f.marriageTimeline != null && f.marriageTimeline != 'Any')
        'marriage_timeline': f.marriageTimeline,
      if (f.willingToRelocate != null && f.willingToRelocate != 'Any')
        'willing_to_relocate': f.willingToRelocate,
      if (hasChildren != null) 'has_children': hasChildren,
    };
  }

  Future<void> _recordDiscoveryInventory(
    DiscoveryFilter filter, {
    required bool hasProfiles,
    bool explicitSearch = false,
  }) async {
    if (!SupabaseService.isInitialized ||
        SupabaseService.currentUserId == null) {
      return;
    }
    if (state.lane != DiscoveryLane.fresh) return;
    final fingerprint = jsonEncode({
      'user': SupabaseService.currentUserId,
      'explicit': explicitSearch,
      'has_profiles': hasProfiles,
      'filters': _mapFilterToJson(filter),
    });
    final lastSync = _lastInventorySyncAt;
    if (_lastInventoryFingerprint == fingerprint &&
        lastSync != null &&
        DateTime.now().difference(lastSync) < const Duration(minutes: 5)) {
      return;
    }
    try {
      await SupabaseService.client.rpc(
        'record_discovery_inventory',
        params: {
          'p_filters': _mapFilterToJson(filter),
          'p_has_profiles': hasProfiles,
          'p_explicit_search': explicitSearch,
        },
      );
      _lastInventoryFingerprint = fingerprint;
      _lastInventorySyncAt = DateTime.now();
    } catch (error) {
      // Notification state is an optimization and must never delay or replace
      // a successfully loaded Discovery feed.
      debugPrint('[DiscoveryFeedCubit] Inventory state sync deferred: $error');
    }
  }

  String? _enumToken(String? value) {
    final raw = value?.trim();
    if (raw == null || raw.isEmpty || raw.toLowerCase() == 'any') {
      return null;
    }
    return raw.toLowerCase().replaceAll(RegExp(r'[\s-]+'), '_');
  }

  String? _maritalStatusToken(String? value) {
    final token = _enumToken(value);
    if (token == null) return null;
    return token == 'never_married' ? 'no' : token;
  }

  /// Fetches real candidates and their stated compatibility preferences.
  ///
  /// [onRevisionToken] asks for the revision token in the same round trip;
  /// the server reads it before the page so it is never newer than the rows.
  Future<List<DiscoveryProfile>> _getPool({
    DiscoveryFilter? filter,
    required int requestVersion,
    ValueChanged<String?>? onRevisionToken,
  }) async {
    if (!SupabaseService.isInitialized) {
      throw StateError('Discovery requires a Supabase connection.');
    }
    final currentUserId = await SupabaseService.currentUserIdOrRefresh();
    if (currentUserId == null) {
      throw StateError('Please sign in to view discovery profiles.');
    }

    try {
      final timings = Stopwatch()..start();
      // The feed RPC returns nothing for a viewer who is not yet live, so
      // readiness only turns that into a specific message. It runs beside the
      // RPC and its message takes priority over the RPC's result or error.
      final readiness = _Outcome.of(_assertViewerDiscoveryReady(currentUserId));

      final payload =
          filter != null ? _mapFilterToJson(filter) : <String, dynamic>{};
      if (filter?.effectiveMaxDistanceKm != null &&
          !_discoveryLocationPrepared) {
        await LocationService.refreshDiscoveryLocation();
        _discoveryLocationPrepared = true;
      }
      final List<Map<String, dynamic>> rows;
      try {
        rows = await _fetchFeedRows(
          viewerId: currentUserId,
          payload: payload,
          filter: filter ?? state.activeFilter,
          onRevisionToken: onRevisionToken,
          onCaughtUp: (v) {
            if (_isCurrentRequest(requestVersion)) _caughtUp = v;
          },
        );
      } catch (_) {
        (await readiness).throwIfFailed();
        rethrow;
      }
      (await readiness).throwIfFailed();
      if (!_isCurrentRequest(requestVersion)) return const [];

      final feedMs = timings.elapsedMilliseconds;
      perfMark('discovery: feed rpc ${feedMs}ms');
      // Race fix: stale discovery responses must not advance the shared cursor
      // or overwrite a newer filter/load request.
      if (!_isCurrentRequest(requestVersion)) return const [];
      _updateBackendCursor(rows);
      final existing = state.status == FeedStatus.loadingMore
          ? state.profiles.map((entry) => entry.profile.id).toSet()
          : const <String>{};
      for (final row in rows) {
        if (existing.contains(row['user_id'])) continue;
        if (row['discovery_earlier'] == true) {
          _earlier.add(row['user_id'].toString());
        }
        if (row['discovery_updated'] == true) {
          _updated.add(row['user_id'].toString());
        }
      }
      final photoOwners = rows
          .where((row) => ((row['photo_count'] as num?)?.toInt() ?? 0) > 0)
          .map((row) => row['user_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toList(growable: false);
      final candidateIds = rows
          .map((row) => row['user_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toList(growable: false);

      // Relationship context and the one batched photo-signing call are
      // independent. Running them together removes a full network round-trip
      // from cold Discovery without increasing request count or egress.
      final enrichment = await Future.wait<dynamic>([
        _attachPriorMatchContext(rows),
        photoOwners.isEmpty
            ? Future<Map<String, String>>.value(const {})
            : _loadPublicPhotoUrls(photoOwners),
        candidateIds.isEmpty
            ? Future<Map<String, Map<String, bool>>>.value(const {})
            : _loadTrustSummaries(candidateIds),
      ]);
      final signedUrls = enrichment[1] as Map<String, String>;
      final trustByUser = enrichment[2] as Map<String, Map<String, bool>>;
      for (final row in rows) {
        // Feed rows must never expose private Storage paths as image URLs.
        row.remove('photo_url');
        row.remove('photo_urls');
        final signedUrl = signedUrls[row['user_id']?.toString()];
        if (signedUrl != null && signedUrl.isNotEmpty) {
          row['photo_url'] = signedUrl;
        }
        final trust = trustByUser[row['user_id']?.toString()];
        if (trust != null) {
          row['is_verified'] = trust['photo_verified'] ?? false;
          row['guardian_connected'] = trust['guardian_connected'] ?? false;
          row['guardian_managed'] = trust['guardian_managed'] ?? false;
          row['established_member'] = trust['established_member'] ?? false;
        }
      }
      final contextMs = timings.elapsedMilliseconds - feedMs;
      perfMark('discovery: photo links, context, trust ${contextMs}ms');
      if (!_isCurrentRequest(requestVersion)) return const [];
      final profiles = await compute(parseProfilesInBackground, rows);
      final parseMs = timings.elapsedMilliseconds - feedMs - contextMs;
      if (!_isCurrentRequest(requestVersion)) return const [];
      if (kDebugMode) {
        debugPrint(
          'DiscoveryFeedCubit: ${profiles.length} profiles in '
          '${timings.elapsedMilliseconds}ms '
          '(feed ${feedMs}ms, parallel enrichment ${contextMs}ms, '
          'parse ${parseMs}ms).',
        );
      }
      return profiles;
    } catch (e) {
      debugPrint('DiscoveryFeedCubit: Supabase discovery failed: $e');
      rethrow;
    }
  }

  /// One round trip for a page and, when asked, its revision token. Falls
  /// back to the two-call path while a database without
  /// get_discovery_feed_page is still being served during a rollout.
  Future<List<Map<String, dynamic>>> _fetchFeedRows({
    required String viewerId,
    required Map<String, dynamic> payload,
    required ValueChanged<bool> onCaughtUp,
    required DiscoveryFilter filter,
    ValueChanged<String?>? onRevisionToken,
  }) async {
    final params = <String, dynamic>{
      'p_viewer_id': viewerId,
      'p_cursor_score': _backendCursorScore,
      'p_cursor_id': _backendCursorId,
      'p_page_size': _batchSize,
      'p_filters': {
        ...payload,
        'browse_mode':
            state.lane == DiscoveryLane.fresh ? 'continuous' : state.lane.name
      },
    };
    if (_feedPageAvailable) {
      try {
        final response = await SupabaseService.client.rpc(
          'get_discovery_feed_page',
          params: {...params, 'p_include_revision': onRevisionToken != null},
        );
        final page = Map<String, dynamic>.from(response as Map);
        if (params['p_cursor_id'] == null) {
          onCaughtUp(page['caught_up'] == true);
        }
        final token = page['revision_token']?.toString();
        onRevisionToken?.call(token == null || token.isEmpty ? null : token);
        return (page['rows'] as List<dynamic>)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
      } on PostgrestException catch (error) {
        // PGRST202: function not found in the schema cache.
        if (error.code != 'PGRST202') rethrow;
        _feedPageAvailable = false;
      }
    }
    if (onRevisionToken != null) {
      onRevisionToken(await _readDiscoveryRevisionToken(filter));
    }
    final response = await SupabaseService.client.rpc(
      'get_discovery_feed',
      params: params,
    );
    return (response as List<dynamic>)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  Future<Map<String, Map<String, bool>>> _loadTrustSummaries(
    List<String> userIds,
  ) async {
    try {
      final response = await SupabaseService.client.rpc(
        'get_member_trust_summaries',
        params: {'p_user_ids': userIds.take(20).toList(growable: false)},
      );
      final result = <String, Map<String, bool>>{};
      for (final raw in response as List<dynamic>) {
        final row = Map<String, dynamic>.from(raw as Map);
        final id = row['user_id']?.toString();
        if (id == null || id.isEmpty) continue;
        result[id] = {
          'photo_verified': row['photo_verified'] as bool? ?? false,
          'guardian_connected': row['guardian_connected'] as bool? ?? false,
          'guardian_managed': row['guardian_managed'] as bool? ?? false,
          'established_member': row['established_member'] as bool? ?? false,
        };
      }
      return result;
    } catch (error) {
      // Trust badges are presentational. A failed summary request must not
      // blank an otherwise valid discovery page.
      debugPrint('DiscoveryFeedCubit: trust summary unavailable: $error');
      return const {};
    }
  }

  Future<void> _assertViewerDiscoveryReady(String currentUserId) async {
    final readyAt = _viewerReadyAt;
    if (_readyViewerId == currentUserId &&
        readyAt != null &&
        DateTime.now().difference(readyAt) < _viewerReadinessFreshness) {
      return;
    }
    final profile = await MyAccountSnapshot.instance.profile(currentUserId);

    if (profile == null) {
      throw StateError('Complete your profile before browsing discovery.');
    }

    if (profile['visibility'] != 'visible') {
      throw StateError('Your profile must be visible before discovery.');
    }

    if (profile['onboarding_completed'] != true) {
      throw StateError('Complete your profile before browsing discovery.');
    }

    if (profile['approved_at'] == null) {
      throw StateError(
        'Your primary photo must pass the safety scan before discovery.',
      );
    }

    final profileId = profile['id'] as String?;
    if (profileId == null || profileId.isEmpty) {
      throw StateError('Complete your profile before browsing discovery.');
    }

    final photos = await SupabaseService.client
        .from('photos')
        .select('id')
        .eq('profile_id', profileId)
        .eq('order_index', 0)
        .eq('status', 'active')
        .eq('admin_approved', true)
        .eq('nsfw_cleared', true)
        .limit(1);

    if ((photos as List<dynamic>).isEmpty) {
      throw StateError(
        'Add an approved profile photo before browsing discovery.',
      );
    }
    _readyViewerId = currentUserId;
    _viewerReadyAt = DateTime.now();
  }

  /// Adds one bounded card-context projection for candidates already returned
  /// in this page. Relationship history and compatibility preferences share a
  /// single RPC, avoiding both N+1 work and a second enrichment round trip.
  Future<void> _attachPriorMatchContext(
    List<Map<String, dynamic>> rows,
  ) async {
    if (rows.isEmpty) return;
    final candidateIds = rows
        .map((row) => row['user_id']?.toString())
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (candidateIds.isEmpty) return;

    dynamic response;
    try {
      response = await SupabaseService.client.rpc(
        'get_prior_match_context',
        params: {'p_candidate_user_ids': candidateIds},
      );
    } catch (error) {
      // Relationship context is optional enrichment. The primary feed RPC has
      // already enforced safety visibility, so a transient context failure
      // must not replace valid profiles with a full-screen error.
      debugPrint('DiscoveryFeedCubit: card context unavailable: $error');
      return;
    }
    final contextByUser = <String, Map<String, dynamic>>{
      for (final raw in response as List<dynamic>)
        if ((raw as Map)['candidate_user_id'] != null)
          raw['candidate_user_id'].toString(): Map<String, dynamic>.from(raw),
    };
    for (final row in rows) {
      final prior = contextByUser[row['user_id']?.toString()];
      if (prior != null) row.addAll(prior);
    }
  }

  Future<Map<String, String>> _loadPublicPhotoUrls(
    List<String> ownerUserIds,
  ) async {
    final version = _requestVersion;
    try {
      return await signFeedPhotos(ownerUserIds, (missing) {
        if (_isCurrentRequest(version)) deferPhotoReads(missing);
      });
    } catch (error) {
      // Profiles remain browsable with a privacy-safe placeholder while a
      // transient signing service failure recovers.
      if (_isCurrentRequest(version)) deferPhotoReads(ownerUserIds);
      debugPrint('DiscoveryFeedCubit: failed to batch sign photo URLs: $error');
      return const {};
    }
  }

  @protected
  Future<Map<String, String>> signFeedPhotos(
    List<String> ids,
    void Function(List<String>) onBatchUnavailable,
  ) =>
      ProfilePhotoService.instance.getAuthorizedPhotoUrls(
        ownerUserIds: ids,
        onBatchUnavailable: onBatchUnavailable,
      );

  @protected
  void deferPhotoReads(Iterable<String> ids) => _deferredPhotos.addAll(ids);

  // A photo service error doesn't change the feed revision. Retry only
  // failed public cards on the next revision check or return from detail.
  // The latter normally reuses the main slot just signed for the gallery.
  Future<void> recoverPublicPhotos({String? openedId}) async {
    if (isClosed ||
        _deferredPhotos.isEmpty ||
        state.status != FeedStatus.loaded) {
      return;
    }
    bool eligible(DiscoveryProfile profile) =>
        profile.photoUrl == null &&
        profile.photoCount > 0 &&
        profile.effectivePhotoPrivacy == 'public' &&
        (openedId == null || profile.id == openedId);
    final ids = state.profiles
        .map((entry) => entry.profile)
        .where(eligible)
        .map((profile) => profile.id)
        .where(_deferredPhotos.contains)
        .take(50)
        .toList(growable: false);
    if (ids.isEmpty) return;
    final version = _requestVersion;
    // Claim the work before awaiting. An authorized empty result is final.
    _deferredPhotos.removeAll(ids);
    final urls = await _loadPublicPhotoUrls(ids);
    if (!_isCurrentRequest(version) || urls.isEmpty) return;
    emit(state.copyWith(profiles: [
      for (final entry in state.profiles)
        if (eligible(entry.profile) &&
            ids.contains(entry.profile.id) &&
            (urls[entry.profile.id]?.isNotEmpty ?? false))
          FeedProfile(
            profile: entry.profile.copyWith(photoUrl: urls[entry.profile.id]),
            isWildCard: entry.isWildCard,
            lastActiveAt: entry.lastActiveAt,
          )
        else
          entry,
    ]));
  }

  /// Reconciles only relationship metadata for cards already in memory. This
  /// avoids re-running ranking, pagination and photo signing when a match is
  /// opened/closed or a profile is blocked/reported.
  Future<void> _refreshRelationshipContext(String revisionToken) async {
    final version = _requestVersion;
    final currentProfiles = state.profiles;
    if (currentProfiles.isEmpty) {
      _loadedRevisionToken = revisionToken;
      return;
    }

    try {
      final response = await SupabaseService.client.rpc(
        'get_prior_match_context',
        params: {
          'p_candidate_user_ids': currentProfiles
              .map((entry) => entry.profile.id)
              .toSet()
              .toList(growable: false),
        },
      );
      final contextByUser = <String, Map<String, dynamic>>{
        for (final raw in response as List<dynamic>)
          if ((raw as Map)['candidate_user_id'] != null)
            raw['candidate_user_id'].toString(): Map<String, dynamic>.from(raw),
      };
      final updated = <FeedProfile>[];
      for (final entry in currentProfiles) {
        final prior = contextByUser[entry.profile.id];
        // Missing context means this card is no longer safe/visible to this
        // viewer (block, report, suspension or privacy change).
        if (prior == null) continue;
        final previousAt = _optionalTimestamp(prior['previous_match_at']);
        final endedAt = _optionalTimestamp(prior['previous_match_ended_at']);
        final availableAt = _optionalTimestamp(prior['rematch_available_at']);
        updated.add(FeedProfile(
          profile: entry.profile.copyWith(
            previousMatchAt: previousAt,
            previousMatchEndedAt: endedAt,
            priorMatchCount: (prior['prior_match_count'] as num?)?.toInt() ?? 0,
            rematchAvailableAt: availableAt,
            relationshipState: prior['relationship_state']?.toString(),
            clearPreviousMatchAt: previousAt == null,
            clearPreviousMatchEndedAt: endedAt == null,
            clearRematchAvailableAt: availableAt == null,
          ),
          isWildCard: entry.isWildCard,
          lastActiveAt: entry.lastActiveAt,
        ));
      }
      if (!_isCurrentRequest(version)) return;
      _loadedRevisionToken = revisionToken;
      emit(state.copyWith(
        status: updated.isEmpty ? FeedStatus.empty : FeedStatus.loaded,
        profiles: updated,
        clearFailure: true,
      ));
    } catch (error) {
      // Leave both the existing cards and old token intact so the next check
      // retries safely instead of replacing useful content with an error page.
      debugPrint(
        'DiscoveryFeedCubit: relationship-only refresh unavailable: $error',
      );
    }
  }

  DateTime? _optionalTimestamp(Object? value) {
    if (value is DateTime) return value;
    return value == null ? null : DateTime.tryParse(value.toString());
  }

  Future<void> _emitDiscoveryError(
    Object error, {
    bool keepProfiles = false,
    DiscoveryFilter? fallbackFilter,
  }) async {
    if (isClosed) return;
    final stateError = error is StateError ? error.message : null;
    final normalized = stateError?.toLowerCase() ?? '';
    final profileNotReady = normalized.contains('complete your profile') ||
        normalized.contains('profile must be visible') ||
        normalized.contains('approved profile photo') ||
        normalized.contains('primary photo must pass');
    final authenticationRequired = normalized.contains('sign in') ||
        normalized.contains('authenticated session');

    var isOffline = false;
    if (!profileNotReady &&
        !authenticationRequired &&
        ConnectivityService.isInitialized) {
      await ConnectivityService.instance.checkNow();
      isOffline = !ConnectivityService.instance.hasNetworkInterface;
      if (isClosed) return;
    }

    final kind = profileNotReady
        ? DiscoveryFailureKind.profileNotReady
        : authenticationRequired
            ? DiscoveryFailureKind.authenticationRequired
            : isOffline
                ? DiscoveryFailureKind.offline
                : DiscoveryFailureKind.unavailable;
    final message = switch (kind) {
      DiscoveryFailureKind.offline =>
        'No internet connection. Saved profiles remain available and reconnection is automatic.',
      DiscoveryFailureKind.unavailable =>
        'Profiles are temporarily unavailable. Please try again.',
      DiscoveryFailureKind.profileNotReady =>
        stateError ?? 'Unable to load profiles. Please try again.',
      DiscoveryFailureKind.authenticationRequired =>
        'Please sign in to view discovery profiles.',
    };
    final preserveProfiles = keepProfiles || state.profiles.isNotEmpty;
    emit(state.copyWith(
      status: preserveProfiles ? FeedStatus.loaded : FeedStatus.error,
      profiles: preserveProfiles ? state.profiles : const [],
      hasMore: preserveProfiles ? state.hasMore : false,
      activeFilter: fallbackFilter,
      errorMessage: message,
      failureKind: kind,
    ));
  }

  /// Keeps already loaded cards usable while the device is offline. A later
  /// connectivity transition triggers a normal revision-aware refresh.
  void markOffline() {
    if (isClosed) return;
    final preserveProfiles = state.profiles.isNotEmpty;
    emit(state.copyWith(
      status: preserveProfiles ? FeedStatus.loaded : FeedStatus.error,
      errorMessage:
          'No internet connection. Saved profiles remain available and reconnection is automatic.',
      failureKind: DiscoveryFailureKind.offline,
    ));
  }
}

/// Holds a future's value or error so it can run alongside other work and be
/// inspected later without an unhandled-error report in between.
class _Outcome<T> {
  const _Outcome._(this._value, this._error, this._stackTrace);

  final T? _value;
  final Object? _error;
  final StackTrace? _stackTrace;

  static Future<_Outcome<T>> of<T>(Future<T> future) => future.then(
        (value) => _Outcome<T>._(value, null, null),
        onError: (Object error, StackTrace stackTrace) =>
            _Outcome<T>._(null, error, stackTrace),
      );

  void throwIfFailed() {
    final error = _error;
    if (error != null) Error.throwWithStackTrace(error, _stackTrace!);
  }

  T get valueOrThrow {
    throwIfFailed();
    return _value as T;
  }
}
