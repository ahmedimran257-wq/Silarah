// SILARAH — Filter Preset Service (Feature 9)
// Persists up to 3 named DiscoveryFilter presets via
// shared_preferences as JSON.
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../cubits/discovery/discovery_filter.dart';
import 'supabase_service.dart';
import '../data/education_levels.dart';

class FilterPreset {
  const FilterPreset({required this.name, required this.filter});

  final String name;
  final DiscoveryFilter filter;

  Map<String, dynamic> toJson() => {
        'name': name,
        'ageMin': filter.ageMin,
        'ageMax': filter.ageMax,
        'sect': filter.sect,
        'deenLevel': filter.deenLevel,
        'trustFilter': filter.trustFilter,
        'activeDays': filter.activeDays,
        'joinedDays': filter.joinedDays,
        'maxDistanceKm': filter.maxDistanceKm,
        'familyType': filter.familyType,
        'openToDivorced': filter.openToDivorced,
        'genderPref': filter.genderPref,
        'maritalStatus': filter.maritalStatus,
        'hasChildren': filter.hasChildren,
        'educationMin': filter.educationMin,
        'distanceLabel': filter.distanceLabel,
        'stateName': filter.stateName,
        'cityId': filter.cityId,
        'cityName': filter.cityName,
        'motherTongue': filter.motherTongue,
        'community': filter.community,
        'livingExpectation': filter.livingExpectation,
        'quranMemorization': filter.quranMemorization,
        'marriageTimeline': filter.marriageTimeline,
        'willingToRelocate': filter.willingToRelocate,
        'diasporaMode': filter.diasporaMode,
        'diasporaCountries': filter.diasporaCountries,
        'browseCountries': filter.browseCountries,
      };

  factory FilterPreset.fromJson(Map<String, dynamic> j) {
    return FilterPreset(
      name: j['name'] as String? ?? 'Preset',
      filter: DiscoveryFilter(
        ageMin: j['ageMin'] as int?,
        ageMax: j['ageMax'] as int?,
        sect: j['sect'] as String?,
        deenLevel: j['deenLevel'] as String?,
        trustFilter: j['trustFilter'] as String?,
        activeDays: DiscoveryFilter.activityWindows.contains(j['activeDays'])
            ? j['activeDays'] as int
            : j['activeRecentlyOnly'] == true
                ? 14
                : null,
        joinedDays: DiscoveryFilter.joinWindows.contains(j['joinedDays'])
            ? j['joinedDays'] as int
            : null,
        maxDistanceKm: j['maxDistanceKm'] as int?,
        familyType: j['familyType'] as String?,
        openToDivorced: (j['openToDivorced'] as bool?) ?? false,
        genderPref: j['genderPref'] as String?,
        maritalStatus: j['maritalStatus'] as String?,
        hasChildren: j['hasChildren'] as String?,
        educationMin: canonicalEducationLabel(j['educationMin'] as String?),
        distanceLabel: j['distanceLabel'] as String?,
        stateName: j['stateName'] as String?,
        cityId: j['cityId'] as String?,
        cityName: j['cityName'] as String?,
        motherTongue: j['motherTongue'] as String?,
        community: j['community'] as String?,
        livingExpectation: j['livingExpectation'] as String?,
        quranMemorization: j['quranMemorization'] as String?,
        marriageTimeline: j['marriageTimeline'] as String?,
        willingToRelocate: j['willingToRelocate'] as String?,
        diasporaMode: (j['diasporaMode'] as bool?) ?? false,
        diasporaCountries: j['diasporaCountries'] == null
            ? null
            : List<String>.from(j['diasporaCountries'] as Iterable),
        browseCountries: j['browseCountries'] == null
            ? null
            : List<String>.from(j['browseCountries'] as Iterable),
      ),
    );
  }
}

class FilterPresetService {
  static const _kKey = 'filter_presets';
  static const maxPresets = 3;

  static Future<List<FilterPreset>> load() async {
    if (SupabaseService.currentUserId == null) return [];
    final key = _userKey;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kKey);
    final raw = prefs.getStringList(key) ?? [];
    return raw
        .map((s) {
          try {
            return FilterPreset.fromJson(jsonDecode(s) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<FilterPreset>()
        .toList();
  }

  static Future<void> save(List<FilterPreset> presets) async {
    final key = _userKey;
    final prefs = await SharedPreferences.getInstance();
    if (presets.length > maxPresets) {
      throw ArgumentError.value(presets.length, 'presets.length');
    }
    final saved = await prefs.setStringList(
      key,
      presets.map((p) => jsonEncode(p.toJson())).toList(),
    );
    if (!saved) throw StateError('Could not persist the saved search');
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kKey);
    await prefs.remove(_userKey);
  }

  static String get _userKey {
    final userId = SupabaseService.currentUserId;
    if (userId == null || userId.isEmpty) {
      throw StateError('Authenticated user is required for filter presets.');
    }
    return '${_kKey}_$userId';
  }

  static Future<void> clearForUser(String? userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kKey);
    if (userId != null && userId.isNotEmpty) {
      await prefs.remove('${_kKey}_$userId');
    }
  }
}
