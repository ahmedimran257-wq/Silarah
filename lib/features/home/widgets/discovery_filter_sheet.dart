// SILARAH — Full Filter Bottom Sheet (Feature 8 + 9)
//
// Scrollable, server-authoritative discovery filters with saved presets.
//
// Presets (Feature 9):
//   "Save this filter" → name + persist via FilterPresetService
//   Horizontal preset chips above sections
//   Remove button on each chip → confirm delete
//
// Bottom: "Clear All" + "Apply Filters" buttons.
// Presented through Silarah's shared modal route from discovery filter chips.
import 'package:silarah/l10n/ui_copy.dart';
import 'package:silarah/l10n/member_copy.dart';
import '../../../core/services/supabase_service.dart';
import 'package:silarah/features/pilot/pilot_copy.dart';
import 'package:silarah/features/pilot/search_alerts.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/cubits/discovery/discovery_feed_cubit.dart';
import '../../../core/cubits/discovery/discovery_filter.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../core/services/discovery_filter_options_service.dart';
import '../../../core/services/filter_preset_service.dart';
import '../../../core/services/launch_configuration_service.dart';
import '../../../core/services/country_context_service.dart';
import '../../../core/services/location_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/overlays/silarah_bottom_sheet.dart';
import '../../../core/widgets/overlays/silarah_dialog.dart';
import '../../../core/widgets/loaders/silarah_shimmer.dart';
import '../../../core/widgets/buttons/silarah_pressable.dart';
import '../../../core/widgets/inputs/city_search_field.dart';
import '../../../core/widgets/inputs/region_search_field.dart';
import '../../../core/data/country_data.dart';
import '../../../core/data/education_levels.dart';

// Sheet entry point (called from DiscoveryFilterBar)
Future<void> showDiscoveryFilterSheet(
  BuildContext context, {
  DiscoveryFilter? initial,
  String? scrollToSection,
}) async {
  // The sheet paints its own rounded surface inside a DraggableScrollableSheet,
  // which fills the route. A transparent route keeps the theme's sheet surface
  // from showing as an empty band above it.
  await showSilarahBottomSheet<void>(
    context: context,
    builder: (sheetCtx) => BlocProvider.value(
      value: context.read<DiscoveryFeedCubit>(),
      child: DiscoveryFilterSheet(
        initial:
            initial ?? context.read<DiscoveryFeedCubit>().state.activeFilter,
        scrollToSection: scrollToSection,
      ),
    ),
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    useSafeArea: true,
  );
}

// Main widget
class DiscoveryFilterSheet extends StatefulWidget {
  const DiscoveryFilterSheet({
    super.key,
    required this.initial,
    this.scrollToSection,
  });

  final DiscoveryFilter initial;
  final String? scrollToSection;

  @override
  State<DiscoveryFilterSheet> createState() => _DiscoveryFilterSheetState();
}

class _DiscoveryFilterSheetState extends State<DiscoveryFilterSheet>
    with WidgetsBindingObserver {
  late DiscoveryFilter _draft;
  bool _loadingPresets = true;
  bool _saving = false;
  List<FilterPreset> _presets = [];
  final _alerts = SearchAlerts();
  Map<String, dynamic> _filters(FilterPreset p) =>
      context.read<DiscoveryFeedCubit>().savedAlertFilters(p.filter);
  bool _checkingAlerts = false;
  bool _alertLoadFailed = false;
  final _cityLabels = <String, String>{};
  List<Map<String, dynamic>> _otherAlerts() {
    if (_loadingPresets || !_alerts.ready) return const [];
    return _alerts.unmatched(_presets.map(_filters));
  }

  Future<void> _readAlerts() async {
    if (_checkingAlerts || _saving || !mounted) return;
    setState(() => _checkingAlerts = true);
    try {
      await _alerts.refresh();
      if (!mounted) return;
      setState(() => _alertLoadFailed = false);
    } catch (_) {
      if (mounted) setState(() => _alertLoadFailed = true);
    } finally {
      if (mounted) setState(() => _checkingAlerts = false);
    }
    if (mounted) await _resolveAlertCities();
  }

  Future<void> _resolveAlertCities() async {
    final ids = _otherAlerts()
        .map((f) => int.tryParse('${f['city_id']}'))
        .whereType<int>()
        .where((id) => !_cityLabels.containsKey('$id'))
        .toSet();
    if (ids.isEmpty) return;
    try {
      final cities = await SupabaseService.client
          .from('cities')
          .select('id,name')
          .inFilter('id', ids.toList());
      if (mounted && _alerts.ready) {
        setState(() {
          for (final city in cities) {
            _cityLabels['${city['id']}'] = city['name'] as String;
          }
        });
      }
    } catch (_) {
      // The user must still be able to stop an alert if a city was retired.
    }
  }

  Future<void> _stopOtherAlert(Map<String, dynamic> filters) async {
    if (!mounted || _saving || !_alerts.ready) return;
    setState(() => _saving = true);
    try {
      await _alerts.change(filters, false);
    } catch (_) {
      if (mounted) _feedback(AppLocalizations.of(context).search_failed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _describeAlert(Map<String, dynamic> filters) {
    final l = AppLocalizations.of(context);
    final state = filters['state_name'];
    final city = filters['city_id'];
    final distance = filters['max_distance_km'];
    final values = <String>[
      if (city != null) _cityLabels['$city'] ?? l.preview_city_label,
      if (state != null) state.toString(),
      if (distance != null)
        context.uiCopyWith('Within {km} km', {'km': distance})
      else if (city == null && state == null)
        context.uiCopy(switch (filters['location_scope']) {
          'same_city' => 'Same City',
          'same_region' => 'Same State / Region',
          _ => 'Across India'
        }),
      if (filters['age_min'] != null || filters['age_max'] != null)
        '${l.preview_age_label} ${filters['age_min'] ?? '…'}–${filters['age_max'] ?? '…'}',
      for (final entry in filters.entries)
        if (entry.key == 'active_days' || entry.key == 'joined_days')
          '${entry.key == 'active_days' ? l.search_recent : l.search_joined} · ${switch (entry.value) {
            7 => l.search_week,
            14 => l.search_fortnight,
            _ => l.search_month
          }}'
        else if (entry.key == 'marriage_timeline')
          switch (entry.value) {
            'asap' => l.search_asap,
            '6_months' => l.search_sixMonths,
            '1_year' => l.search_year,
            '2_plus_years' => l.search_twoYears,
            _ => l.search_unsure
          }
        else if (entry.key == 'education_min' && entry.value is int)
          context.uiCopy(educationLabelForRank(entry.value) ?? l.search_details)
        else if (entry.key == 'willing_to_relocate')
          '${l.search_relocate} · ${entry.value == 'open_to_discussion' ? l.search_discuss : context.uiCopy(entry.value == 'yes' ? 'Yes' : 'No')}'
        else if (entry.key == 'has_children')
          '${context.uiCopy('HAS CHILDREN')} · ${context.uiCopy(entry.value == 'yes' ? 'Yes' : 'No')}'
        else if (const {
          'sect',
          'family_type',
          'deen_level',
          'trust_filter',
          'living_expectation',
          'gender_pref',
          'quran_memorization',
          'marital_status',
          'community',
          'mother_tongue'
        }.contains(entry.key))
          context.uiCopy(discoveryFacetLabel(entry.value.toString()))
    ];
    return values.join(' · ');
  }

  Future<bool> _changeAlert(FilterPreset p, bool? on) async {
    if (_saving || !mounted) return false;
    final filters = _filters(p);
    setState(() => _saving = true);
    try {
      if (!_alerts.ready) await _alerts.refresh();
      if (!mounted) return false;
      if (on == true && !await confirmAlert(context, p.name)) return false;
      if (!mounted) return false;
      await _alerts.change(filters, on);
      return true;
    } catch (_) {
      if (mounted) _feedback(AppLocalizations.of(context).search_failed);
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _bell(FilterPreset p) {
    final key = alertKey(_filters(p));
    final enabled = _alerts.enabled.containsKey(key);
    return AlertBell(
        name: p.name,
        enabled: enabled,
        fresh: _alerts.enabled[key] == true,
        onToggle: _saving || _checkingAlerts
            ? null
            : () {
                if (!_alerts.ready) {
                  unawaited(_readAlerts());
                } else {
                  unawaited(_changeAlert(p, !enabled));
                }
              });
  }

  bool _showSaveField = false;
  final _presetNameCtrl = TextEditingController();
  DiscoveryFilterOptions _options = DiscoveryFilterOptions.empty;
  bool _optionsLoading = true;
  bool _optionsLoadFailed = false;
  bool _singleCountryLaunch = true;
  bool _cityResolving = false;
  bool _choosingPlace = false;
  bool get _hasPlace => _draft.cityId != null || _draft.stateName != null;
  bool get _canApply => !_cityResolving && !(_choosingPlace && !_hasPlace);
  int _locationInputRevision = 0;

  // Section GlobalKeys for scroll-to
  final _genderKey = GlobalKey();
  final _ageKey = GlobalKey();
  final _sectKey = GlobalKey();
  final _deenKey = GlobalKey();
  final _eduKey = GlobalKey();
  final _familyKey = GlobalKey();
  final _maritalKey = GlobalKey();
  final _childrenKey = GlobalKey();
  final _verifiedKey = GlobalKey();
  final _distanceKey = GlobalKey();
  final _locationKey = GlobalKey();
  final _tongueKey = GlobalKey();
  final _communityKey = GlobalKey();
  final _livingKey = GlobalKey();
  final _diasporaKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _draft = widget.initial;
    _loadPresets();
    if (pilotEnabled) {
      WidgetsBinding.instance.addObserver(this);
      unawaited(_readAlerts());
    }
    _loadLiveOptions();
    _loadLaunchConfiguration();
    if (widget.scrollToSection != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _scrollTo(widget.scrollToSection!));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_readAlerts());
  }

  @override
  void dispose() {
    if (pilotEnabled) WidgetsBinding.instance.removeObserver(this);
    _presetNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPresets() async {
    try {
      final presets = await FilterPresetService.load();
      if (mounted) {
        setState(() {
          _presets = presets;
          _loadingPresets = false;
        });
        if (pilotEnabled) unawaited(_resolveAlertCities());
      }
    } catch (_) {
      if (mounted) setState(() => _loadingPresets = false);
      if (mounted) _feedback(AppLocalizations.of(context).search_failed);
    }
  }

  void _feedback(String message) {
    // The parent Scaffold is behind the modal sheet. Keep validation here
    // where it is visible, including while the search keyboard is open.
    unawaited(showSilarahDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceMid,
        title: UiText.verbatim(AppLocalizations.of(ctx).search_saved,
            style: AppTypography.screenTitle.copyWith(fontSize: 18)),
        content: UiText.verbatim(message, style: AppTypography.body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: UiText.verbatim(MaterialLocalizations.of(ctx).okButtonLabel,
                style: AppTypography.body
                    .copyWith(color: AppColors.champagneGold)),
          ),
        ],
      ),
    ));
  }

  Future<bool> _persist(List<FilterPreset> next) async {
    if (_saving || _loadingPresets) return false;
    setState(() => _saving = true);
    try {
      await FilterPresetService.save(next);
      if (mounted) setState(() => _presets = next);
      return true;
    } catch (_) {
      if (mounted) _feedback(AppLocalizations.of(context).search_failed);
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _loadLiveOptions() async {
    try {
      final options = await DiscoveryFilterOptionsService.load();
      if (mounted) {
        setState(() {
          _options = options;
          _optionsLoading = false;
          _optionsLoadFailed = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _options = DiscoveryFilterOptions.empty;
          _optionsLoading = false;
          _optionsLoadFailed = true;
        });
      }
    }
  }

  Future<void> _loadLaunchConfiguration() async {
    final config = await LaunchConfigurationService.load();
    if (!mounted) return;
    setState(() {
      _singleCountryLaunch = config.isSingleCountry;
      if (_singleCountryLaunch) {
        _draft = _draft.copyWith(
          diasporaMode: false,
          clearDiasporaCountries: true,
          clearBrowseCountries: true,
          clearDistanceLabel: _draft.distanceLabel == 'Same Country' ||
              _draft.distanceLabel == 'Anywhere',
          clearMaxDistance: false,
        );
      }
    });
  }

  void _scrollTo(String section) {
    final key = switch (section) {
      'activity' || 'plans' => _locationKey,
      'gender' => _genderKey,
      'age' => _ageKey,
      'sect' => _sectKey,
      'deen' => _deenKey,
      'education' => _eduKey,
      'family' => _familyKey,
      'marital' => _maritalKey,
      'children' => _childrenKey,
      'verified' => _verifiedKey,
      'all_india' ||
      'distance' ||
      'location' =>
        _singleCountryLaunch ? _locationKey : _distanceKey,
      'diaspora' => _diasporaKey,
      'tongue' => _tongueKey,
      'community' => _communityKey,
      'living' => _livingKey,
      _ => _genderKey,
    };
    final ctx = key.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx,
          duration: MediaQuery.disableAnimationsOf(ctx)
              ? Duration.zero
              : const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic);
    }
  }

  Future<void> _savePreset() async {
    final name = _presetNameCtrl.text.trim();
    if (name.isEmpty) return;
    final l = AppLocalizations.of(context);
    if (_presets.length >= FilterPresetService.maxPresets) {
      _feedback(l.search_full);
      return;
    }
    if (_presets.any((p) => p.name.toLowerCase() == name.toLowerCase())) {
      _feedback(l.search_duplicate);
      return;
    }
    final updated = [..._presets, FilterPreset(name: name, filter: _draft)];
    if (await _persist(updated) && mounted) {
      FocusScope.of(context).unfocus();
      setState(() {
        _showSaveField = false;
        _presetNameCtrl.clear();
      });
    }
  }

  Future<void> _deletePreset(int index) async {
    final preset = _presets[index];
    final confirmed = await showSilarahDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceMid,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: UiText(AppLocalizations.of(context).search_remove,
            style: AppTypography.screenTitle.copyWith(fontSize: 18)),
        content: UiText(
          context.uiCopyWith('Remove "{name}"?', {'name': preset.name}),
          style: AppTypography.bodyMuted,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: UiText(context.uiCopy('Cancel'), style: AppTypography.body),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: UiText(context.uiCopy('Delete'),
                style: AppTypography.body.copyWith(color: AppColors.softCoral)),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      final updated = List<FilterPreset>.from(_presets)..removeAt(index);
      if (pilotEnabled &&
          !updated.any((other) =>
              alertKey(_filters(other)) == alertKey(_filters(preset)))) {
        if (!await _changeAlert(preset, false) || !mounted) return;
      }
      await _persist(updated);
    }
  }

  void _applyPreset(FilterPreset preset) {
    if (pilotEnabled && _alerts.enabled[alertKey(_filters(preset))] == true) {
      unawaited(_changeAlert(preset, null));
    }
    setState(() {
      _choosingPlace = false;
      _draft = preset.filter.isAcrossIndia
          ? preset.filter.acrossIndia()
          : preset.filter;
      _locationInputRevision++;
    });
  }

  String _applyLabel(BuildContext context) {
    if (_cityResolving) return context.uiCopy('Verifying city…');
    if (!_canApply) return context.uiCopy('Choose a place');
    return switch (_draft.activeCount) {
      0 => context.uiCopy('Show all profiles'),
      1 => context.uiCopy('Apply 1 filter'),
      final count =>
        context.uiCopyWith('Apply {count} filters', {'count': count}),
    };
  }

  void _apply() {
    context.read<DiscoveryFeedCubit>().applyFilter(_draft);
    Navigator.pop(context);
  }

  void _clearAll() {
    setState(() {
      _choosingPlace = false;
      _draft = DiscoveryFilter.empty;
      _locationInputRevision++;
    });
  }

  void _selectDistance(String? v) {
    final radius = RegExp(r'^(\d+)km$').firstMatch(v ?? '')?.group(1);
    setState(() {
      _choosingPlace = false;
      _locationInputRevision++;
      _draft = _draft.copyWith(
        distanceLabel: v,
        maxDistanceKm: int.tryParse(radius ?? ''),
        clearDistanceLabel: v == null,
        clearMaxDistance: radius == null,
        clearState: v != null,
        clearCity: v != null,
        diasporaMode: false,
        clearDiasporaCountries: true,
        clearBrowseCountries: true,
      );
    });
  }

  void _selectIndiaScope(IndiaSearchArea area) {
    switch (area) {
      case IndiaSearchArea.acrossIndia:
      case IndiaSearchArea.place:
        setState(() {
          _choosingPlace = area == IndiaSearchArea.place;
          if (!_choosingPlace || !_hasPlace) _draft = _draft.acrossIndia();
          _locationInputRevision++;
        });
      case IndiaSearchArea.sameCity:
        _selectDistance('Same City');
      case IndiaSearchArea.sameState:
        _selectDistance('Same State / Region');
      case IndiaSearchArea.radius:
        _selectDistance('${_draft.effectiveMaxDistanceKm ?? 50}km');
    }
  }

  void _selectState(RegionResult region) {
    setState(() {
      _draft = _draft.copyWith(
        stateName: region.name,
        clearCity: true,
        clearDistanceLabel: true,
        clearMaxDistance: true,
        diasporaMode: false,
        clearDiasporaCountries: true,
        clearBrowseCountries: true,
      );
      _locationInputRevision++;
    });
  }

  Future<void> _selectCity(CityResult city) async {
    if (_cityResolving) return;
    final selectionRevision = _locationInputRevision;
    setState(() => _cityResolving = true);
    final resolution = await LocationService.resolveCity(city);
    if (!mounted) return;
    if (selectionRevision != _locationInputRevision) {
      setState(() => _cityResolving = false);
      return;
    }
    if (!resolution.isSuccess) {
      setState(() {
        _cityResolving = false;
        _locationInputRevision++;
      });
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          content: UiText(
            resolution.errorMessage ??
                'That city could not be verified. Search and try again.',
          ),
        ));
      return;
    }
    setState(() {
      _cityResolving = false;
      _draft = _draft.copyWith(
        stateName: city.state.trim().isEmpty ? _draft.stateName : city.state,
        cityId: resolution.cityId,
        cityName: city.city,
        clearDistanceLabel: true,
        clearMaxDistance: true,
        diasporaMode: false,
        clearDiasporaCountries: true,
        clearBrowseCountries: true,
      );
      _locationInputRevision++;
    });
  }

  List<String> _withAny(List<String> values, {String? selected}) {
    final normalized = <String, String>{};
    for (final value in values) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) continue;
      normalized[trimmed.toLowerCase()] = trimmed;
    }
    if (selected != null && selected.trim().isNotEmpty) {
      normalized[selected.trim().toLowerCase()] = selected.trim();
    }
    final live = normalized.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return ['Any', ...live];
  }

  List<String> _educationOptions() {
    // Use the same order and labels as the editor, including when no
    // matching profile has been indexed for a given level yet.
    final selected = _draft.educationMin;
    return [
      'Any',
      ...educationLevels,
      if (selected != null && !educationLevels.contains(selected)) selected
    ];
  }

  String _facetLabel(String value) => discoveryFacetLabel(value);

  List<String> _optionLabels(List<String> options) {
    return options
        .map((value) => value == 'Any' ? 'Any' : _facetLabel(value))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final bottomPad = MediaQuery.of(context).viewInsets.bottom +
        MediaQuery.of(context).padding.bottom;
    final saveLabel = _showSaveField ? l.common_button_cancel : l.search_save;
    final saveIcon =
        Icon(_showSaveField ? Icons.close : Icons.bookmark_add_outlined);
    void toggleSave() {
      if (!_showSaveField &&
          _presets.length >= FilterPresetService.maxPresets) {
        _feedback(l.search_full);
        return;
      }
      setState(() => _showSaveField = !_showSaveField);
    }

    final saveAction = _saving || _loadingPresets ? null : toggleSave;
    final genderOptions = <String?>[
      null,
      ..._withAny(_options.genders, selected: _draft.genderPref).skip(1),
    ];
    final genderLabels = [
      'Any',
      ...genderOptions.skip(1).whereType<String>().map(_facetLabel),
    ];
    final sectOptions = _withAny(_options.sects, selected: _draft.sect);
    final deenOptions =
        _withAny(_options.deenLevels, selected: _draft.deenLevel);
    final educationOptions = _educationOptions();
    final familyOptions =
        _withAny(_options.familyTypes, selected: _draft.familyType);
    final maritalOptions =
        _withAny(_options.maritalStatuses, selected: _draft.maritalStatus);
    final tongueOptions =
        _withAny(_options.motherTongues, selected: _draft.motherTongue);
    final communityOptions =
        _withAny(_options.communities, selected: _draft.community);
    final livingOptions = _withAny(
      _options.livingExpectations,
      selected: _draft.livingExpectation,
    );

    final initial = widget.scrollToSection ?? 'location';
    Widget? shortcut;
    Widget group(String id, String title, IconData icon, Set<String> sections,
        List<Object?> values, List<Widget> children) {
      final count = values.where((v) => v != null).length;
      final tile = Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: AppColors.surfaceGlass,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: count > 0
                  ? AppColors.champagneGold.withValues(alpha: .5)
                  : AppColors.cardBorder),
        ),
        child: ExpansionTile(
          key: PageStorageKey('filters-$id'),
          initiallyExpanded: sections.contains(initial),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          childrenPadding: const EdgeInsets.fromLTRB(14, 4, 14, 16),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          collapsedShape: const Border(),
          shape: const Border(),
          iconColor: AppColors.champagneGold,
          collapsedIconColor: AppColors.slateMist,
          leading: Icon(icon, size: 22, color: AppColors.champagneGold),
          title: Row(children: [
            Expanded(
                child: UiText.verbatim(title,
                    style: AppTypography.body
                        .copyWith(fontWeight: FontWeight.w600))),
            if (count > 0)
              Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: UiText.verbatim('$count',
                      style: AppTypography.caption
                          .copyWith(color: AppColors.champagneGold))),
          ]),
          children: children,
        ),
      );
      if (sections.contains(initial)) shortcut = tile;
      return tile;
    }

    Widget window({required bool activity}) {
      final days = activity
          ? DiscoveryFilter.activityWindows
          : DiscoveryFilter.joinWindows;
      return _RadioGroup<int?>(
        options: [null, ...days],
        labels: [
          'Any',
          for (final day in days)
            switch (day) {
              7 => l.search_week,
              14 => l.search_fortnight,
              _ => l.search_month
            }
        ],
        value: activity ? _draft.activeDays : _draft.joinedDays,
        onChanged: (value) => setState(() {
          _draft = activity
              ? _draft.copyWith(
                  activeDays: value, clearActiveDays: value == null)
              : _draft.copyWith(
                  joinedDays: value, clearJoinedDays: value == null);
        }),
      );
    }

    return DraggableScrollableSheet(
      initialChildSize: 0.92,
      minChildSize: 0.5,
      maxChildSize: 0.97,
      builder: (ctx, scrollCtrl) {
        return Container(
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            border: Border(top: BorderSide(color: AppColors.cardBorder)),
          ),
          child: Column(
            children: [
              // Handle
              const Center(child: SilarahSheetHandle()),

              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 10, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          UiText(context.uiCopy('Refine discovery'),
                              style: AppTypography.screenTitle
                                  .copyWith(fontSize: 20)),
                          const SizedBox(height: 2),
                          AnimatedSwitcher(
                            duration: AppDimensions.durationTransition,
                            child: UiText(
                              _draft.activeCount == 0
                                  ? l.search_free
                                  : _draft.activeCount == 1
                                      ? context.uiCopy('1 preference selected')
                                      : context.uiCopyWith(
                                          '{count} preferences selected',
                                          {'count': _draft.activeCount}),
                              key: ValueKey(_draft.activeCount),
                              style: AppTypography.caption,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (MediaQuery.sizeOf(context).width >= 390 &&
                        MediaQuery.textScalerOf(context).scale(14) <= 16)
                      ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 140),
                          child: TextButton.icon(
                              icon: saveIcon,
                              label: UiText.verbatim(saveLabel,
                                  textAlign: TextAlign.center),
                              onPressed: saveAction))
                    else
                      IconButton(
                          tooltip: saveLabel,
                          icon: saveIcon,
                          onPressed: saveAction),
                  ],
                ),
              ),

              // Save preset field
              if (_showSaveField)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                  child: Row(children: [
                    Expanded(
                      child: _SheetTextField(
                        controller: _presetNameCtrl,
                        hint: l.search_name,
                      ),
                    ),
                    const SizedBox(width: 8),
                    SilarahPressable(
                      semanticLabel: l.search_save,
                      onTap: _canApply && !_saving ? _savePreset : null,
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: AppColors.champagneGold,
                          borderRadius:
                              BorderRadius.circular(AppDimensions.radiusButton),
                        ),
                        child: Icon(Icons.check_rounded,
                            color: AppColors.obsidianNight, size: 20),
                      ),
                    ),
                  ]),
                ),

              if (_presets.isNotEmpty && !_showSaveField)
                Semantics(
                  label: l.search_saved,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      for (var i = 0; i < _presets.length; i++)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 8),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            InputChip(
                              label: UiText.verbatim(_presets[i].name,
                                  style: AppTypography.chipLabel),
                              avatar: Icon(Icons.bookmark_outline_rounded,
                                  size: 18, color: AppColors.champagneGold),
                              backgroundColor: AppColors.surfaceGlass,
                              deleteButtonTooltipMessage: l.search_remove,
                              onPressed: _saving
                                  ? null
                                  : () => _applyPreset(_presets[i]),
                              onDeleted:
                                  _saving ? null : () => _deletePreset(i),
                            ),
                            if (pilotEnabled) _bell(_presets[i])
                          ]),
                        ),
                    ]),
                  ),
                ),
              Divider(color: AppColors.divider, height: 1),
              if (_optionsLoading)
                SilarahLinearProgress(
                  height: 1,
                  color: AppColors.champagneGold,
                  trackColor: AppColors.surfaceGlass,
                ),
              if (_optionsLoadFailed)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                  child: UiText(
                    context.uiCopy(
                        'Live filter options could not be loaded. Broad filters remain available.'),
                    style: AppTypography.caption.copyWith(
                      color: AppColors.softCoral,
                    ),
                  ),
                ),

              // Scrollable content
              Expanded(
                child: Builder(
                  builder: (context) {
                    final other = pilotEnabled
                        ? _otherAlerts()
                        : const <Map<String, dynamic>>[];
                    final sections = <Widget>[
                      if (pilotEnabled && _alertLoadFailed)
                        TextButton.icon(
                            icon: const Icon(Icons.refresh),
                            label: UiText.verbatim(
                                '${MemberCopy.alertLoadFailed(context)} ${l.common_button_retry}'),
                            onPressed: _checkingAlerts || _saving
                                ? null
                                : _readAlerts),
                      if (other.isNotEmpty)
                        OtherSearchAlerts(
                            alerts: other,
                            describe: _describeAlert,
                            onDisable: _saving || _checkingAlerts
                                ? null
                                : _stopOtherAlert),
                      group(
                          'location', l.search_location, Icons.place_outlined, {
                        'location',
                        'distance',
                        'all_india',
                        'diaspora'
                      }, [
                        if (!_draft.isAcrossIndia) _draft.locationScope
                      ], [
                        if (_singleCountryLaunch) ...[
                          _SectionLabel(
                              key: _locationKey, label: 'LOCATION IN INDIA'),
                          const SizedBox(height: 8),
                          IndiaLocationSelector(
                            filter: _draft,
                            choosingPlace: _choosingPlace,
                            onSelected: _selectIndiaScope,
                            onRadiusChanged: (km) => _selectDistance('${km}km'),
                          ),
                        ] else ...[
                          _SectionLabel(key: _distanceKey, label: 'DISTANCE'),
                          const SizedBox(height: 8),
                          _MultiChipGroup(
                            options: const [
                              'Anywhere',
                              'Same City',
                              'Same State / Region',
                              '25km',
                              '50km',
                              '100km',
                              '250km',
                              'Same Country',
                            ],
                            selected: _draft.distanceLabel,
                            onChanged: _selectDistance,
                          ),
                          if (_draft.effectiveMaxDistanceKm case final km?)
                            _RadiusControl(
                                km: km,
                                onChanged: (value) =>
                                    _selectDistance('${value}km')),
                        ],
                        if (_singleCountryLaunch &&
                            (_choosingPlace || _hasPlace)) ...[
                          const SizedBox(height: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              RegionSearchField(
                                key: ValueKey(
                                  'filter-state-${_draft.stateName}-$_locationInputRevision',
                                ),
                                countryCode: 'IN',
                                initialValue: _draft.stateName,
                                hint: 'Search any Indian state or UT',
                                onSelected: _selectState,
                                onCleared: () => setState(() {
                                  _choosingPlace = true;
                                  _draft = _draft.copyWith(
                                    clearState: true,
                                    clearCity: true,
                                  );
                                  _locationInputRevision++;
                                }),
                              ),
                              const SizedBox(height: 10),
                              CitySearchField(
                                key: ValueKey(
                                  'filter-city-${_draft.cityId}-${_draft.stateName}-$_locationInputRevision',
                                ),
                                countryCode: 'IN',
                                regionName: _draft.stateName,
                                initialValue: _draft.cityName,
                                hint: 'Search for a city or village',
                                enabled: !_cityResolving,
                                onSelected: _selectCity,
                                onCleared: () => setState(() {
                                  _choosingPlace = true;
                                  _draft = _draft.copyWith(clearCity: true);
                                  _locationInputRevision++;
                                }),
                              ),
                              if (_cityResolving) ...[
                                const SizedBox(height: 8),
                                UiText(
                                  'Verifying city…',
                                  style: AppTypography.caption.copyWith(
                                    color: AppColors.champagneGold,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                        if (!_singleCountryLaunch) ...[
                          const _SectionLabel(label: 'BROWSE COUNTRIES'),
                          const SizedBox(height: 8),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              UiText(
                                context.uiCopy(
                                    'Explore members currently living in selected countries.'),
                                style: AppTypography.caption.copyWith(
                                  color: AppColors.slateMist,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  ...(_draft.browseCountries ?? []).map((code) {
                                    final country = kAllCountries.firstWhere(
                                      (c) => c.iso2 == code,
                                      orElse: () => CountryInfo(
                                        iso2: code,
                                        dialCode: '',
                                        name: code,
                                      ),
                                    );
                                    return Chip(
                                      backgroundColor: AppColors.champagneGold
                                          .withValues(alpha: 0.12),
                                      side: BorderSide(
                                        color: AppColors.goldBorder,
                                      ),
                                      label: UiText(
                                        '${country.flag} ${country.name}',
                                        style: AppTypography.chipLabel.copyWith(
                                          color: AppColors.champagneGold,
                                        ),
                                      ),
                                      onDeleted: () {
                                        setState(() {
                                          final current = List<String>.from(
                                            _draft.browseCountries ?? [],
                                          )..remove(code);
                                          _draft = _draft.copyWith(
                                            browseCountries: current,
                                            clearBrowseCountries:
                                                current.isEmpty,
                                          );
                                        });
                                      },
                                      deleteIconColor: AppColors.champagneGold,
                                    );
                                  }),
                                  ActionChip(
                                    backgroundColor: AppColors.surfaceGlass,
                                    side: BorderSide(
                                      color: AppColors.cardBorder,
                                    ),
                                    avatar: Icon(
                                      Icons.public_rounded,
                                      color: AppColors.slateMist,
                                      size: 16,
                                    ),
                                    label: UiText(
                                      (_draft.browseCountries ?? []).isEmpty
                                          ? 'Choose countries'
                                          : 'Change countries',
                                      style: AppTypography.chipLabel,
                                    ),
                                    onPressed: () =>
                                        _showCountrySelector(diaspora: false),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          _SectionLabel(
                              key: _diasporaKey, label: 'DIASPORA MODE'),
                          const SizedBox(height: 8),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _ToggleRow(
                                label: 'Enable Diaspora Mode',
                                value: _draft.diasporaMode,
                                onChanged: (v) {
                                  setState(() {
                                    _draft = _draft.copyWith(
                                      diasporaMode: v,
                                      clearDiasporaCountries: !v,
                                      clearBrowseCountries: v,
                                      clearDistanceLabel: v,
                                      clearMaxDistance: v,
                                    );
                                  });
                                },
                              ),
                              if (_draft.diasporaMode) ...[
                                const SizedBox(height: 12),
                                UiText(
                                  context.uiCopy('Target Home Countries'),
                                  style: AppTypography.caption,
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    ...(_draft.diasporaCountries ?? [])
                                        .map((code) {
                                      final country = kAllCountries.firstWhere(
                                        (c) => c.iso2 == code,
                                        orElse: () => CountryInfo(
                                            iso2: code,
                                            dialCode: '',
                                            name: code),
                                      );
                                      return Chip(
                                        backgroundColor: AppColors.champagneGold
                                            .withValues(alpha: 0.12),
                                        side: BorderSide(
                                            color: AppColors.goldBorder),
                                        label: UiText(
                                          '${country.flag} ${country.name}',
                                          style: AppTypography.chipLabel
                                              .copyWith(
                                                  color:
                                                      AppColors.champagneGold),
                                        ),
                                        onDeleted: () {
                                          setState(() {
                                            final current = List<String>.from(
                                                _draft.diasporaCountries ?? []);
                                            current.remove(code);
                                            _draft = _draft.copyWith(
                                              diasporaCountries: current,
                                              clearDiasporaCountries:
                                                  current.isEmpty,
                                            );
                                          });
                                        },
                                        deleteIconColor:
                                            AppColors.champagneGold,
                                      );
                                    }),
                                    ActionChip(
                                      backgroundColor: AppColors.surfaceGlass,
                                      side: BorderSide(
                                          color: AppColors.cardBorder),
                                      avatar: Icon(Icons.add,
                                          color: AppColors.slateMist, size: 16),
                                      label: UiText(
                                          context.uiCopy('Add Country'),
                                          style: AppTypography.chipLabel),
                                      onPressed: () =>
                                          _showCountrySelector(diaspora: true),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 20),
                        ],
                      ]),
                      group('activity', l.search_activity,
                          Icons.schedule_rounded, {
                        'activity'
                      }, [
                        _draft.activeDays,
                        _draft.joinedDays
                      ], [
                        _SectionLabel(label: l.search_recent),
                        const SizedBox(height: 8),
                        window(activity: true),
                        const SizedBox(height: 18),
                        _SectionLabel(label: l.search_joined),
                        const SizedBox(height: 8),
                        window(activity: false),
                      ]),
                      group('plans', l.search_plans,
                          Icons.favorite_border_rounded, {
                        'plans',
                        'living'
                      }, [
                        _draft.marriageTimeline,
                        _draft.willingToRelocate,
                        _draft.livingExpectation
                      ], [
                        _SectionLabel(label: l.search_timeline),
                        const SizedBox(height: 8),
                        _RadioGroup<String?>(
                          options: const [
                            null,
                            'asap',
                            '6_months',
                            '1_year',
                            '2_plus_years',
                            'not_sure'
                          ],
                          labels: [
                            'Any',
                            l.search_asap,
                            l.search_sixMonths,
                            l.search_year,
                            l.search_twoYears,
                            l.search_unsure
                          ],
                          value: _draft.marriageTimeline,
                          onChanged: (v) => setState(() => _draft =
                              _draft.copyWith(
                                  marriageTimeline: v,
                                  clearMarriageTimeline: v == null)),
                        ),
                        const SizedBox(height: 18),
                        _SectionLabel(label: l.search_relocate),
                        const SizedBox(height: 8),
                        _RadioGroup<String?>(
                          options: const [
                            null,
                            'yes',
                            'no',
                            'open_to_discussion'
                          ],
                          labels: ['Any', 'Yes', 'No', l.search_discuss],
                          value: _draft.willingToRelocate,
                          onChanged: (v) => setState(() => _draft =
                              _draft.copyWith(
                                  willingToRelocate: v,
                                  clearWillingToRelocate: v == null)),
                        ),
                        const SizedBox(height: 18),
                        _SectionLabel(
                            key: _livingKey, label: 'POST-MARRIAGE LIVING'),
                        const SizedBox(height: 8),
                        _MultiChipGroup(
                          options: livingOptions,
                          optionLabels: _optionLabels(livingOptions),
                          selected: _draft.livingExpectation,
                          onChanged: (v) =>
                              setState(() => _draft = _draft.copyWith(
                                    livingExpectation: v,
                                    clearLivingExpectation: v == null,
                                  )),
                        ),
                      ]),
                      group('details', l.search_details,
                          Icons.person_outline_rounded, {
                        'gender',
                        'age',
                        'education',
                        'marital',
                        'children'
                      }, [
                        _draft.genderPref,
                        _draft.ageMin ?? _draft.ageMax,
                        _draft.educationMin,
                        _draft.maritalStatus,
                        _draft.hasChildren
                      ], [
                        if (genderOptions.length > 2 ||
                            _draft.genderPref != null) ...[
                          _SectionLabel(
                              key: _genderKey, label: 'GENDER PREFERENCE'),
                          const SizedBox(height: 8),
                          _RadioGroup<String?>(
                            options: genderOptions,
                            labels: genderLabels,
                            value: _draft.genderPref,
                            onChanged: (v) => setState(() => _draft =
                                _draft.copyWith(
                                    genderPref: v, clearGenderPref: v == null)),
                          ),
                          const SizedBox(height: 20),
                        ],
// AGE RANGE
                        Row(children: [
                          Expanded(
                              child: _SectionLabel(
                                  key: _ageKey, label: 'AGE RANGE')),
                          Flexible(
                              child: TextButton(
                                  onPressed: _draft.ageMin == null &&
                                          _draft.ageMax == null
                                      ? null
                                      : () => setState(() => _draft =
                                          _draft.copyWith(clearAgeRange: true)),
                                  child: const UiText('Any age',
                                      textAlign: TextAlign.end))),
                        ]),
                        const SizedBox(height: 8),
                        _AgeRangeField(
                          min: (_draft.ageMin ?? 18).toDouble(),
                          max: (_draft.ageMax ?? 65).toDouble(),
                          onChanged: (lo, hi) =>
                              setState(() => _draft = _draft.copyWith(
                                    clearAgeRange: lo == 18 && hi == 65,
                                    ageMin: lo.round(),
                                    ageMax: hi.round(),
                                  )),
                        ),
                        const SizedBox(height: 20),
// EDUCATION MINIMUM
                        _SectionLabel(key: _eduKey, label: 'EDUCATION MINIMUM'),
                        const SizedBox(height: 8),
                        _DropdownRow(
                          value: _draft.educationMin ?? 'Any',
                          options: educationOptions,
                          onChanged: (v) =>
                              setState(() => _draft = _draft.copyWith(
                                    educationMin: v == 'Any' ? null : v,
                                    clearEducationMin: v == 'Any',
                                  )),
                        ),
                        const SizedBox(height: 20),
// MARITAL STATUS
                        _SectionLabel(
                            key: _maritalKey, label: 'MARITAL STATUS'),
                        const SizedBox(height: 8),
                        _MultiChipGroup(
                          options: maritalOptions,
                          optionLabels: _optionLabels(maritalOptions),
                          selected: _draft.maritalStatus,
                          onChanged: (v) =>
                              setState(() => _draft = _draft.copyWith(
                                    maritalStatus: v,
                                    clearMaritalStatus: v == null,
                                  )),
                        ),
                        const SizedBox(height: 20),

// HAS CHILDREN
                        _SectionLabel(key: _childrenKey, label: 'HAS CHILDREN'),
                        const SizedBox(height: 8),
                        _RadioGroup<String?>(
                          options: const [null, 'No', 'Yes'],
                          labels: const ["Doesn't matter", 'No', 'Yes'],
                          value: _draft.hasChildren,
                          onChanged: (v) =>
                              setState(() => _draft = _draft.copyWith(
                                    hasChildren: v,
                                    clearHasChildren: v == null,
                                  )),
                        ),
                      ]),
                      group('faith', l.search_faith,
                          Icons.verified_user_outlined, {
                        'sect',
                        'deen',
                        'verified'
                      }, [
                        _draft.sect,
                        _draft.deenLevel,
                        _draft.trustFilter
                      ], [
// SECT
                        _SectionLabel(key: _sectKey, label: 'SECT'),
                        const SizedBox(height: 8),
                        _MultiChipGroup(
                          options: sectOptions,
                          optionLabels: _optionLabels(sectOptions),
                          selected: _draft.sect,
                          onChanged: (v) => setState(() => _draft =
                              _draft.copyWith(sect: v, clearSect: v == null)),
                        ),
                        const SizedBox(height: 20),

// DEEN LEVEL
                        _SectionLabel(key: _deenKey, label: 'DEEN LEVEL'),
                        const SizedBox(height: 8),
                        _MultiChipGroup(
                          options: deenOptions,
                          optionLabels: _optionLabels(deenOptions),
                          selected: _draft.deenLevel,
                          onChanged: (v) => setState(() => _draft =
                              _draft.copyWith(
                                  deenLevel: v, clearDeenLevel: v == null)),
                        ),
                        const SizedBox(height: 20),
                        _SectionLabel(key: _verifiedKey, label: 'TRUST CHECKS'),
                        const SizedBox(height: 8),
                        _RadioGroup<String?>(
                          options: const [
                            null,
                            'photo',
                            'guardian',
                          ],
                          labels: const [
                            'Any trust level',
                            'Photo verified',
                            'Guardian connected',
                          ],
                          value: _draft.trustFilter,
                          onChanged: (value) => setState(() {
                            _draft = _draft.copyWith(
                              trustFilter: value,
                              clearTrustFilter: value == null,
                            );
                          }),
                        ),
                      ]),
                      group('family', l.search_family,
                          Icons.people_outline_rounded, {
                        'family',
                        'tongue',
                        'community'
                      }, [
                        _draft.familyType,
                        _draft.motherTongue,
                        _draft.community
                      ], [
// FAMILY TYPE
                        _SectionLabel(key: _familyKey, label: 'FAMILY TYPE'),
                        const SizedBox(height: 8),
                        _MultiChipGroup(
                          options: familyOptions,
                          optionLabels: _optionLabels(familyOptions),
                          selected: _draft.familyType,
                          onChanged: (v) =>
                              setState(() => _draft = _draft.copyWith(
                                    familyType: v,
                                    clearFamilyType: v == null,
                                  )),
                        ),
                        const SizedBox(height: 20),
                        _SectionLabel(
                          key: _tongueKey,
                          label: 'MOTHER TONGUE',
                        ),
                        const SizedBox(height: 8),
                        _DropdownRow(
                          value: _draft.motherTongue ?? 'Any',
                          options: tongueOptions,
                          onChanged: (v) =>
                              setState(() => _draft = _draft.copyWith(
                                    motherTongue: v == 'Any' ? null : v,
                                    clearMotherTongue: v == 'Any',
                                  )),
                        ),
                        const SizedBox(height: 20),

                        _SectionLabel(
                          key: _communityKey,
                          label: 'COMMUNITY / BIRADARI',
                        ),
                        const SizedBox(height: 8),
                        _DropdownRow(
                          value: _draft.community ?? 'Any',
                          options: communityOptions,
                          onChanged: (v) =>
                              setState(() => _draft = _draft.copyWith(
                                    community: v == 'Any' ? null : v,
                                    clearCommunity: v == 'Any',
                                  )),
                        ),
                      ]),
                    ];
                    // A shortcut can target an offscreen section. Mount it first
                    // so ensureVisible can reach the exact requested field.
                    final target = shortcut;
                    if (target != null && sections.first != target) {
                      sections.remove(target);
                      sections.insert(0, target);
                    }
                    return ListView.builder(
                      controller: scrollCtrl,
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                      itemCount: sections.length,
                      itemBuilder: (context, index) => sections[index],
                    );
                  },
                ),
              ),

              // Bottom buttons
              Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 16 + bottomPad),
                child: Row(
                  children: [
                    Expanded(
                      child: SilarahPressable(
                        onTap: _clearAll,
                        haptic: true,
                        child: Container(
                          constraints: const BoxConstraints(
                              minHeight: AppDimensions.buttonHeight),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 8),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: AppColors.surfaceGlass,
                            borderRadius: BorderRadius.circular(
                                AppDimensions.radiusButton),
                            border: Border.all(color: AppColors.cardBorder),
                          ),
                          child: UiText(context.uiCopy('Clear All'),
                              style: AppTypography.body),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: SilarahPressable(
                        onTap: _canApply ? _apply : null,
                        haptic: true,
                        child: Container(
                          constraints: const BoxConstraints(
                              minHeight: AppDimensions.buttonHeight),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 8),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _canApply
                                ? AppColors.champagneGold
                                : AppColors.surfaceGlassHover,
                            borderRadius: BorderRadius.circular(
                                AppDimensions.radiusButton),
                          ),
                          child: AnimatedSwitcher(
                            duration: AppDimensions.durationTransition,
                            child: UiText.verbatim(
                              _applyLabel(context),
                              key: ValueKey((
                                _draft.activeCount,
                                _canApply,
                                _cityResolving
                              )),
                              textAlign: TextAlign.center,
                              style: _canApply
                                  ? AppTypography.button
                                  : AppTypography.button
                                      .copyWith(color: AppColors.slateMist),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showCountrySelector({required bool diaspora}) {
    final searchCtrl = TextEditingController();
    final tempSelected = List<String>.from(
      diaspora
          ? (_draft.diasporaCountries ?? [])
          : (_draft.browseCountries ?? []),
    );

    showSilarahBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surfaceElevated,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final query = searchCtrl.text.toLowerCase().trim();
            final filtered = kAllCountries.where((c) {
              return c.name.toLowerCase().contains(query) ||
                  c.iso2.toLowerCase().contains(query);
            }).toList();

            return Container(
              height: MediaQuery.of(context).size.height * 0.7,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      UiText(
                        diaspora ? 'Select Home Countries' : 'Choose Countries',
                        style: AppTypography.screenTitle.copyWith(fontSize: 18),
                      ),
                      IconButton(
                        tooltip: context.uiCopy('Close'),
                        icon: Icon(Icons.close, color: AppColors.slateMist),
                        onPressed: () => Navigator.pop(sheetCtx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: searchCtrl,
                    style: AppTypography.body,
                    decoration: InputDecoration(
                      hintText: context.uiCopy('Search countries...'),
                      hintStyle: AppTypography.bodyMuted,
                      prefixIcon:
                          Icon(Icons.search, color: AppColors.slateMist),
                      fillColor: AppColors.surfaceGlass,
                      filled: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppColors.cardBorder),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppColors.cardBorder),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppColors.champagneGold),
                      ),
                    ),
                    onChanged: (_) => setSheetState(() {}),
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final country = filtered[index];
                        final isSel = tempSelected.contains(country.iso2);
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: UiText(
                            country.flag,
                            style: const TextStyle(fontSize: 24),
                          ),
                          title: UiText(
                            country.name,
                            style: AppTypography.body.copyWith(
                              color: isSel
                                  ? AppColors.champagneGold
                                  : AppColors.pearlWhite,
                              fontWeight:
                                  isSel ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                          trailing: isSel
                              ? Icon(Icons.check_circle,
                                  color: AppColors.champagneGold)
                              : Icon(Icons.circle_outlined,
                                  color: AppColors.slateMist),
                          onTap: () {
                            setSheetState(() {
                              if (isSel) {
                                tempSelected.remove(country.iso2);
                              } else if (tempSelected.length < 20) {
                                tempSelected.add(country.iso2);
                              }
                            });
                          },
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: AppDimensions.buttonHeight,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.champagneGold,
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppDimensions.radiusButton),
                        ),
                      ),
                      onPressed: () {
                        setState(() {
                          if (diaspora) {
                            _draft = _draft.copyWith(
                              diasporaCountries: tempSelected,
                              clearDiasporaCountries: tempSelected.isEmpty,
                              clearBrowseCountries: true,
                              clearDistanceLabel: true,
                              clearMaxDistance: true,
                            );
                          } else {
                            _draft = _draft.copyWith(
                              browseCountries: tempSelected,
                              clearBrowseCountries: tempSelected.isEmpty,
                              diasporaMode: false,
                              clearDiasporaCountries: true,
                              clearDistanceLabel: true,
                              clearMaxDistance: true,
                            );
                          }
                        });
                        Navigator.pop(sheetCtx);
                      },
                      child: UiText(
                        context.uiCopyWith(
                            'Apply ({count})', {'count': tempSelected.length}),
                        style: AppTypography.button,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

// Sub-widgets
class _SectionLabel extends StatelessWidget {
  const _SectionLabel({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => UiText(label,
      style: AppTypography.sectionLabel.copyWith(
        color: AppColors.slateMist,
        letterSpacing: 0.6,
      ));
}

class _RadioGroup<T> extends StatelessWidget {
  const _RadioGroup({
    required this.options,
    required this.labels,
    required this.value,
    required this.onChanged,
  });
  final List<T> options;
  final List<String> labels;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppDimensions.space8,
      runSpacing: AppDimensions.space8,
      children: List.generate(options.length, (i) {
        final opt = options[i];
        final isSelected = opt == value;
        return SilarahPressable(
          haptic: true,
          onTap: () => onChanged(opt),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(
                horizontal: AppDimensions.space14,
                vertical: AppDimensions.space8),
            decoration: BoxDecoration(
              color: isSelected
                  ? AppColors.champagneGold.withValues(alpha: 0.15)
                  : AppColors.transparent,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: isSelected
                    ? AppColors.champagneGold
                    : AppColors.cardBorder.withValues(alpha: 0.72),
                width: 1.5,
              ),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                width: 19,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 100),
                  opacity: isSelected ? 1 : 0,
                  child: Icon(
                    Icons.check_rounded,
                    size: 14,
                    color: AppColors.champagneGold,
                  ),
                ),
              ),
              Flexible(
                  child: UiText(labels[i],
                      style: AppTypography.chipLabel.copyWith(
                        color: isSelected
                            ? AppColors.champagneGold
                            : AppColors.slateMist,
                      ))),
            ]),
          ),
        );
      }),
    );
  }
}

class _MultiChipGroup extends StatelessWidget {
  const _MultiChipGroup({
    required this.options,
    this.optionLabels,
    required this.selected,
    required this.onChanged,
  });
  final List<String> options;
  final List<String>? optionLabels;
  final String? selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppDimensions.space8,
      runSpacing: AppDimensions.space8,
      children: List.generate(options.length, (i) {
        final val = options[i];
        final label = optionLabels?[i] ?? val;
        final isAny = val == 'Any';
        final isSelected = isAny ? selected == null : selected == val;
        return SilarahPressable(
          haptic: true,
          onTap: () => onChanged(isAny ? null : (selected == val ? null : val)),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(
                horizontal: AppDimensions.space14,
                vertical: AppDimensions.space8),
            decoration: BoxDecoration(
              color: isSelected
                  ? AppColors.champagneGold.withValues(alpha: 0.15)
                  : AppColors.transparent,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: isSelected
                    ? AppColors.champagneGold
                    : AppColors.cardBorder.withValues(alpha: 0.72),
                width: 1.5,
              ),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                width: 19,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 100),
                  opacity: isSelected ? 1 : 0,
                  child: Icon(
                    Icons.check_rounded,
                    size: 14,
                    color: AppColors.champagneGold,
                  ),
                ),
              ),
              Flexible(
                  child: UiText(label,
                      style: AppTypography.chipLabel.copyWith(
                        color: isSelected
                            ? AppColors.champagneGold
                            : AppColors.slateMist,
                      ))),
            ]),
          ),
        );
      }),
    );
  }
}

class _AgeRangeField extends StatefulWidget {
  const _AgeRangeField({
    required this.min,
    required this.max,
    required this.onChanged,
  });
  final double min;
  final double max;
  final void Function(double, double) onChanged;

  @override
  State<_AgeRangeField> createState() => _AgeRangeFieldState();
}

class _AgeRangeFieldState extends State<_AgeRangeField> {
  late RangeValues _values;

  @override
  void initState() {
    super.initState();
    _values = RangeValues(widget.min, widget.max);
  }

  @override
  void didUpdateWidget(covariant _AgeRangeField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.min != widget.min || oldWidget.max != widget.max) {
      _values = RangeValues(widget.min, widget.max);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: _AgeLabel(age: _values.start.round())),
            const SizedBox(width: 8),
            Flexible(child: _AgeLabel(age: _values.end.round())),
          ],
        ),
        const SizedBox(height: 8),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: AppColors.champagneGold,
            inactiveTrackColor: AppColors.surfaceGlassHover,
            thumbColor: AppColors.champagneGold,
            overlayColor: AppColors.champagneGold.withValues(alpha: 0.12),
            rangeThumbShape:
                const RoundRangeSliderThumbShape(enabledThumbRadius: 10),
            trackHeight: 3,
          ),
          child: RangeSlider(
            values: _values,
            min: 18,
            max: 65,
            divisions: 47,
            labels: RangeLabels(
              '${_values.start.round()}',
              '${_values.end.round()}',
            ),
            onChanged: (values) => setState(() => _values = values),
            onChangeEnd: (values) => widget.onChanged(values.start, values.end),
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            UiText('18', style: AppTypography.caption),
            UiText('65', style: AppTypography.caption),
          ],
        ),
      ],
    );
  }
}

class _AgeLabel extends StatelessWidget {
  const _AgeLabel({required this.age});
  final int age;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimensions.space16, vertical: AppDimensions.space8),
      decoration: BoxDecoration(
        color: AppColors.champagneGold.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
        border: Border.all(color: AppColors.goldBorder),
      ),
      child: UiText(context.uiAgeYears(age),
          style: AppTypography.bodyMedium
              .copyWith(color: AppColors.champagneGold)),
    );
  }
}

class _DropdownRow extends StatelessWidget {
  const _DropdownRow({
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final String value;
  final List<String> options;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final safe = options.contains(value) ? value : options.first;
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppDimensions.space16, vertical: AppDimensions.space4),
      decoration: BoxDecoration(
        color: AppColors.surfaceGlass,
        borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: DropdownButtonFormField<String>(
        initialValue: safe,
        isExpanded: true,
        isDense: false,
        itemHeight: null,
        style: AppTypography.inputText,
        dropdownColor: AppColors.surfaceElevated,
        decoration: const InputDecoration(
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          errorBorder: InputBorder.none,
          focusedErrorBorder: InputBorder.none,
          disabledBorder: InputBorder.none,
          filled: false,
          fillColor: Colors.transparent,
          contentPadding: EdgeInsets.zero,
        ),
        icon: Icon(Icons.expand_more_rounded, color: AppColors.slateMist),
        items: options
            .map((o) => DropdownMenuItem(
                  value: o,
                  child: UiText(o, style: AppTypography.body),
                ))
            .toList(),
        onChanged: onChanged,
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SilarahPressable(
      onTap: () => onChanged(!value),
      haptic: true,
      child: AnimatedContainer(
        duration: AppDimensions.durationTransition,
        padding: const EdgeInsets.symmetric(
            horizontal: AppDimensions.space16, vertical: AppDimensions.space10),
        decoration: BoxDecoration(
          color: value ? AppColors.goldGlow : AppColors.surfaceGlass,
          borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
          border: Border.all(
              color: value ? AppColors.goldBorder : AppColors.cardBorder),
        ),
        child: Row(
          children: [
            Expanded(child: UiText(label, style: AppTypography.body)),
            Switch(
              value: value,
              onChanged: onChanged,
              activeThumbColor: AppColors.obsidianNight,
              activeTrackColor: AppColors.champagneGold,
              inactiveThumbColor: AppColors.slateMist,
              inactiveTrackColor: AppColors.surfaceGlassHover,
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetTextField extends StatelessWidget {
  const _SheetTextField({required this.controller, required this.hint});
  final TextEditingController controller;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: AppColors.surfaceGlass,
        borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
        border: Border.all(color: AppColors.cardBorder),
      ),
      alignment: Alignment.centerLeft,
      child: TextField(
        controller: controller,
        autofocus: true,
        maxLength: 32,
        style: AppTypography.body,
        decoration: InputDecoration(
          counterText: '',
          hintText: hint,
          hintStyle: AppTypography.bodyMuted,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          errorBorder: InputBorder.none,
          focusedErrorBorder: InputBorder.none,
          disabledBorder: InputBorder.none,
          filled: false,
          fillColor: Colors.transparent,
          contentPadding: const EdgeInsets.symmetric(
              horizontal: AppDimensions.space12, vertical: 0),
        ),
      ),
    );
  }
}

enum IndiaSearchArea {
  acrossIndia('Across India'),
  sameCity('Same City'),
  sameState('Same State / Region'),
  place('Choose a state, city or village'),
  radius;

  const IndiaSearchArea([this._legacyLabel]);
  final String? _legacyLabel;

  String label(BuildContext context) => this == IndiaSearchArea.radius
      ? AppLocalizations.of(context).search_radius
      : context.uiCopy(_legacyLabel!);
}

class IndiaLocationSelector extends StatelessWidget {
  const IndiaLocationSelector({
    super.key,
    required this.filter,
    required this.choosingPlace,
    required this.onSelected,
    required this.onRadiusChanged,
  });

  final DiscoveryFilter filter;
  final bool choosingPlace;
  final ValueChanged<IndiaSearchArea> onSelected;
  final ValueChanged<int> onRadiusChanged;

  @override
  Widget build(BuildContext context) {
    final selected =
        choosingPlace || filter.stateName != null || filter.cityId != null
            ? IndiaSearchArea.place
            : switch (filter.locationScope) {
                'radius' => IndiaSearchArea.radius,
                'same_region' => IndiaSearchArea.sameState,
                'same_city' => IndiaSearchArea.sameCity,
                _ => IndiaSearchArea.acrossIndia,
              };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PopupMenuButton<IndiaSearchArea>(
        initialValue: selected,
        tooltip: context.uiCopy('LOCATION IN INDIA'),
        position: PopupMenuPosition.under,
        color: AppColors.surfaceElevated,
        onSelected: onSelected,
        itemBuilder: (context) => [
          for (final area in IndiaSearchArea.values)
            PopupMenuItem(
              value: area,
              child: Row(children: [
                SizedBox(
                    width: 24,
                    child: area == selected
                        ? Icon(Icons.check_rounded,
                            size: 20, color: AppColors.champagneGold)
                        : null),
                const SizedBox(width: 8),
                Expanded(
                    child: UiText.verbatim(area.label(context),
                        style: AppTypography.body)),
              ]),
            ),
        ],
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.surfaceGlass,
            borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
            border: Border.all(color: AppColors.cardBorder),
          ),
          child: Row(children: [
            Icon(Icons.place_outlined,
                size: 20, color: AppColors.champagneGold),
            const SizedBox(width: 10),
            Expanded(
                child: UiText.verbatim(selected.label(context),
                    style: AppTypography.body)),
            Icon(Icons.expand_more_rounded, color: AppColors.slateMist),
          ]),
        ),
      ),
      if (selected == IndiaSearchArea.radius)
        _RadiusControl(
            km: filter.effectiveMaxDistanceKm!, onChanged: onRadiusChanged),
    ]);
  }
}

class _RadiusControl extends StatelessWidget {
  const _RadiusControl({required this.km, required this.onChanged});
  final int km;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    String distance(int value) =>
        context.uiCopyWith('Within {km} km', {'km': value});
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 8),
      UiText.verbatim(distance(km),
          style:
              AppTypography.caption.copyWith(color: AppColors.champagneGold)),
      Slider(
        value: km.clamp(10, 500).toDouble(),
        min: 10,
        max: 500,
        divisions: 98,
        activeColor: AppColors.champagneGold,
        inactiveColor: AppColors.surfaceGlassHover,
        semanticFormatterCallback: (value) => distance(value.round()),
        onChanged: (value) => onChanged(value.round()),
      ),
    ]);
  }
}

/// Display label for a stored discovery facet value ("shia" -> "Shia",
/// "prefer_not_to_say" -> "Prefer not to say"). Shared by the filter sheet
/// and the filter bar chips so both always show the same words.
String discoveryFacetLabel(String value) {
  if (value == 'no') return 'Never Married';
  if (value == 'prefer_not_to_say') return 'Prefer not to say';
  final words = value
      .replaceAll('_', ' ')
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .map((word) {
    if (word.length <= 1) return word.toUpperCase();
    return '${word[0].toUpperCase()}${word.substring(1)}';
  });
  return words.join(' ');
}
