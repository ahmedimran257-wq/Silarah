// The Calls tab's history list (docs/voice_calling_spec.md 12.5): pages of
// the member's own call log from the server, a filter, a name search,
// "Remove from history" with undo, and the photos the member may see.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/services/profile_photo_service.dart';
import 'call_api.dart';
import 'call_controller.dart';
import 'call_log.dart';

typedef PhotoLoader = Future<Map<String, String>> Function(
    List<String> ownerUserIds);

class CallLogController extends ChangeNotifier {
  CallLogController({
    CallApi? api,
    PhotoLoader? photos,
    this.pageSize = 40,
    DateTime Function()? now,
  })  : _api = api ?? CallApi.instance,
        _now = now ?? DateTime.now,
        _photos = photos ?? _defaultPhotos {
    CallController.historyVersion.addListener(_onHistoryChanged);
  }

  static Future<Map<String, String>> _defaultPhotos(List<String> ids) =>
      ProfilePhotoService.instance.getAuthorizedPhotoUrls(ownerUserIds: ids);

  final CallApi _api;
  CallApi get api => _api;
  final PhotoLoader _photos;
  final DateTime Function() _now;
  final int pageSize;

  CallLogFilter filter = CallLogFilter.all;
  String query = '';
  List<CallLogEntry> entries = const [];

  /// Photo URLs the server allows this member to see, by user id.
  final Map<String, String> photoUrls = {};
  // History, open plans and the Planned filter can need the same avatar.
  // Share unfinished batches, including across a filter change.
  final Map<String, Future<Map<String, String>>> _photoLoads = {};
  final Map<String, DateTime> _retryPhotoAfter = {};

  /// All plans (open and past) for the Planned filter.
  List<CallPlan> plans = const [];

  // Planned calls come as a single list. Match the name visible on the card
  // and never search hidden member details.
  List<CallPlan> matchingPlans(List<CallPlan> source) {
    if (query.isEmpty) return source;
    final name = query.toLowerCase();
    return source
        .where((plan) =>
            !plan.memberUnavailable &&
            plan.displayName.toLowerCase().contains(name))
        .toList(growable: false);
  }

  bool loading = false;
  bool loadingMore = false;
  bool hasMore = true;
  bool failed = false;

  // Only an unfiltered first page can establish that no call history exists.
  // Planned history has its own endpoint and remains reachable either way.
  bool _emptyHistory = false;
  bool get useCompactFilters =>
      _emptyHistory &&
      query.isEmpty &&
      !failed &&
      (filter == CallLogFilter.all || filter == CallLogFilter.planned);

  // Rows removed locally while their undo is still possible.
  final Set<String> _pendingHide = {};
  int _generation = 0;
  Timer? _searchDebounce;
  bool _disposed = false;

  List<CallLogEntry> get visibleEntries => entries
      .where((e) => !_pendingHide.contains(e.requestId))
      .toList(growable: false);

  bool get isEmpty => filter == CallLogFilter.planned
      ? matchingPlans(plans).isEmpty
      : visibleEntries.isEmpty;

  void _onHistoryChanged() => unawaited(load(quiet: true));

  /// First page (or the Planned list). [quiet] keeps the current rows on
  /// screen while it loads.
  Future<void> load({bool quiet = false}) async {
    final generation = ++_generation;
    // This load supersedes any in-flight next page, including its cleanup.
    loadingMore = false;
    if (!quiet || entries.isEmpty) {
      loading = true;
      failed = false;
      _notify();
    }
    try {
      if (filter == CallLogFilter.planned) {
        final next = await _api.plans();
        if (generation != _generation) return;
        plans = next;
        hasMore = false;
        unawaited(loadPlanPhotos(next, generation: generation));
      } else {
        final requestedQuery = query;
        final next = await _api.log(
            filter: filter, query: requestedQuery, limit: pageSize);
        if (generation != _generation) return;
        entries = next;
        if (filter == CallLogFilter.all && requestedQuery.isEmpty) {
          _emptyHistory = next.isEmpty;
        }
        hasMore = next.length >= pageSize;
        unawaited(_loadPhotos(next, generation));
      }
      failed = false;
    } catch (error) {
      if (generation != _generation) return;
      debugPrint('[CallLogController] load failed: $error');
      failed = true;
    } finally {
      if (generation == _generation) {
        loading = false;
        _notify();
      }
    }
  }

  Future<void> loadMore() async {
    if (loading ||
        loadingMore ||
        !hasMore ||
        filter == CallLogFilter.planned ||
        entries.isEmpty) {
      return;
    }
    final generation = _generation;
    loadingMore = true;
    _notify();
    try {
      final next = await _api.log(
          filter: filter, query: query, after: entries.last, limit: pageSize);
      if (generation != _generation) return;
      final known = {for (final e in entries) e.requestId};
      entries = [
        ...entries,
        ...next.where((e) => !known.contains(e.requestId))
      ];
      hasMore = next.length >= pageSize;
      unawaited(_loadPhotos(next, generation));
    } catch (error) {
      debugPrint('[CallLogController] more failed: $error');
    } finally {
      if (generation == _generation) {
        loadingMore = false;
        _notify();
      }
    }
  }

  void setFilter(CallLogFilter next) {
    if (next == filter) return;
    _searchDebounce?.cancel();
    filter = next;
    entries = const [];
    hasMore = true;
    unawaited(load());
  }

  void setQuery(String next) {
    final trimmed = next.trim();
    if (trimmed == query) return;
    query = trimmed;
    _searchDebounce?.cancel();
    if (filter == CallLogFilter.planned) {
      _notify();
      return;
    }
    _searchDebounce = Timer(
        const Duration(milliseconds: 280), () => unawaited(load(quiet: true)));
  }

  Future<void> _loadPhotos(List<CallLogEntry> page, int generation) =>
      loadPhotosFor(
        page
            .where((e) => !e.memberUnavailable)
            .map((e) => e.otherUserId)
            .whereType<String>(),
        generation: generation,
      );

  Future<void> loadPlanPhotos(Iterable<CallPlan> plans, {int? generation}) =>
      loadPhotosFor(
        plans
            .where((p) => !p.memberUnavailable)
            .map((p) => p.otherUserId)
            .whereType<String>(),
        generation: generation,
      );

  // An empty response is a normal outcome for a private or missing
  // photo. Leave initials in place and retry on a future data refresh.
  Future<void> loadPhotosFor(Iterable<String> userIds,
      {int? generation}) async {
    if (_disposed) return;
    final now = _now();
    _retryPhotoAfter.removeWhere((_, until) => !until.isAfter(now));
    final needed = userIds
        .where((id) =>
            id.isNotEmpty &&
            !photoUrls.containsKey(id) &&
            !_retryPhotoAfter.containsKey(id))
        .toSet();
    if (needed.isEmpty) return;
    final fresh = needed.where((id) => !_photoLoads.containsKey(id)).toList();
    // The signing endpoint accepts at most 50 owners in a batch.
    for (var i = 0; i < fresh.length; i += 50) {
      final ids = fresh.skip(i).take(50).toList(growable: false);
      final load = Future.sync(() => _photos(ids));
      for (final id in ids) {
        _photoLoads[id] = load;
      }
    }
    final groups = <Future<Map<String, String>>, List<String>>{};
    for (final id in needed) {
      (groups[_photoLoads[id]!] ??= []).add(id);
    }
    await Future.wait(groups.entries
        .map((group) => _applyPhotos(group.key, group.value, generation)));
  }

  Future<void> _applyPhotos(Future<Map<String, String>> load, List<String> ids,
      int? generation) async {
    Map<String, String> urls;
    var retryAfter = const Duration(minutes: 5);
    try {
      urls = await load;
    } catch (_) {
      urls = const {};
      retryAfter = const Duration(seconds: 30);
    } finally {
      for (final id in ids) {
        if (identical(_photoLoads[id], load)) _photoLoads.remove(id);
      }
    }
    if (_disposed || (generation != null && generation != _generation)) return;
    var changed = false;
    for (final id in ids) {
      final url = urls[id];
      if (url == null || url.isEmpty) {
        _retryPhotoAfter[id] = _now().add(retryAfter);
      } else if (photoUrls[id] != url) {
        photoUrls[id] = url;
        changed = true;
      }
    }
    if (changed) _notify();
  }

  /// Removes [row] from view now; [commit] makes it final on the server.
  /// Returns an undo that restores it (only before [commit] runs).
  ({VoidCallback undo, Future<bool> Function() commit}) removeRow(
      CallLogRow row) {
    final ids = row.requestIds;
    _pendingHide.addAll(ids);
    _notify();
    var done = false;
    return (
      undo: () {
        if (done) return;
        done = true;
        _pendingHide.removeAll(ids);
        _notify();
      },
      commit: () async {
        if (done) return true;
        done = true;
        final ok = await _api.hide(ids);
        if (ok) {
          entries = entries
              .where((e) => !ids.contains(e.requestId))
              .toList(growable: false);
        }
        _pendingHide.removeAll(ids);
        _notify();
        return ok;
      },
    );
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _photoLoads.clear();
    _retryPhotoAfter.clear();
    _searchDebounce?.cancel();
    CallController.historyVersion.removeListener(_onHistoryChanged);
    super.dispose();
  }
}
