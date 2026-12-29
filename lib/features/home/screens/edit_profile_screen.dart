// SILARAH — Edit Profile Screen
//
// Full editable profile with sections matching OnboardingData:
//   Photos · Basic Info · Islamic Identity · About
//   Education & Career · Family · Partner Preferences
//
// Reads current values from OnboardingCubit.
// Save triggers OnboardingCubit.saveAndAdvance and shows
// a success SnackBar before popping.
import 'package:silarah/l10n/ui_copy.dart';
import 'package:silarah/features/pilot/pilot_copy.dart';
import 'package:silarah/features/pilot/profile_tools.dart';
import 'dart:async';
import '../../../core/data/country_languages_data.dart';
import '../../../core/widgets/overlays/silarah_bottom_sheet.dart';
import '../../../core/services/supabase_service.dart';
import '../../../l10n/generated/app_localizations.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../../core/services/profile_write_service.dart';
import '../../../core/cubits/auth/auth_cubit.dart';
import '../../../core/utils/content_filter.dart';
import '../../../core/cubits/discovery/discovery_feed_cubit.dart';
import '../../../core/cubits/onboarding/onboarding_cubit.dart';
import '../../../core/cubits/onboarding/onboarding_state.dart';
import '../../../core/data/country_data.dart';
import '../../../core/data/education_levels.dart';
import '../../../core/models/onboarding_data.dart';
import '../../../core/services/country_context_service.dart';
import '../../../core/services/location_service.dart';
import '../../../core/services/profile_photo_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/buttons/silarah_pressable.dart';
import '../../../core/widgets/country_picker_screen.dart';
import '../../../core/widgets/inputs/city_search_field.dart';
import '../../../core/widgets/inputs/region_search_field.dart';
import '../../../core/widgets/inputs/silarah_field_frame.dart';
import '../../../core/widgets/loaders/silarah_shimmer.dart';
import '../../../core/widgets/overlays/silarah_dialog.dart';
import '../../onboarding/screens/photo_upload_screen.dart';

enum ProfileSection {
  basics('Basic Info', Icons.person_outline_rounded),
  about('About', Icons.format_quote_rounded),
  faith('Faith & lifestyle', Icons.mosque_outlined),
  education('Education & Career', Icons.school_outlined),
  family('Family', Icons.family_restroom_rounded),
  partner('Partner Preferences', Icons.favorite_border_rounded),
  languages('Languages spoken', Icons.translate_rounded),
  income('Annual income · optional', Icons.account_balance_wallet_outlined);

  const ProfileSection(this.label, this.icon);
  final String label;
  final IconData icon;
}

class EditProfileScreen extends StatefulWidget {
  const EditProfileScreen(
      {super.key, this.initialSection = ProfileSection.basics});
  final ProfileSection initialSection;

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  late ProfileSection _section;
  late final int? _originalIncome;
  int? _income;
  late final String _originalCountry;
  late final List<String> _languages;
  late final bool _hadPartnerAge;
  late final String? _originalEducation;
  late final String? _motherTongue;
  bool _leaving = false;

  // Local mutable copies of OnboardingData fields
  late TextEditingController _firstNameCtrl;
  late TextEditingController _lastNameCtrl;
  late TextEditingController _professionCtrl;
  late TextEditingController _bioCtrl;

  late CountryInfo _country;
  RegionResult? _region;
  CityResult? _selectedCity;
  String? _initialRegion;
  String? _initialCity;
  bool _locationChanged = false;

  // Islamic
  Sect? _sect;
  DeenLevel? _deenLevel;
  bool? _praysFive;
  String? _hijabStyle;
  String? _dietType;
  String? _smokingHabit;
  String? _vapingHabit;
  String? _hookahHabit;
  String? _beardStyle; // 'yes','no','prefer_not_to_say'

  // Education & career
  String? _educationLabel;

  // Family
  FamilyType? _familyType;
  int? _siblingCount;
  String? _parentsStatus;
  String? _marriageTimeline;
  String? _willingToRelocate;

  // Partner preferences
  bool _partnerAgeEdited = false;
  double _partnerAgeMin = 22;
  double _partnerAgeMax = 35;
  bool? _openToDivorced;
  bool? _openToWidowed;
  bool? _openToHasChildren;
  bool? _openToDiaspora;

  // About
  List<String> _interests = [];

  Gender? _gender;
  bool _isSaving = false;

  /// Every editable value as loaded, so leaving can tell whether anything
  /// changed. Location changes are tracked by [_locationChanged].
  late final String _initialSnapshot;

  @override
  void initState() {
    super.initState();
    final d = context.read<OnboardingCubit>().currentData;
    _firstNameCtrl = TextEditingController(text: d.firstName ?? '');
    _lastNameCtrl = TextEditingController(text: d.lastName ?? '');
    _professionCtrl = TextEditingController(text: d.profession ?? '');
    _bioCtrl = TextEditingController(text: d.bio ?? '');

    final countryMatches = kAllCountries.where(
      (country) =>
          country.iso2.toUpperCase() == d.countryCode?.trim().toUpperCase(),
    );
    _country = countryMatches.isEmpty ? deviceCountry() : countryMatches.first;
    final locality = d.savedLocality;
    final savedRegion = locality.state;
    _initialRegion = savedRegion;
    if (savedRegion != null) {
      _region = RegionResult(
        id: '',
        name: savedRegion,
        countryCode: _country.iso2,
        country: _country.name,
      );
    }
    _initialCity = locality.city;
    final cityName = locality.city;
    if (cityName != null && d.lat != null && d.lng != null) {
      _selectedCity = CityResult(
        city: cityName,
        state: savedRegion ?? '',
        country: _country.name,
        countryCode: _country.iso2,
        postalCode: d.postalCode ?? '',
        fullAddress: [
          cityName,
          if (savedRegion != null) savedRegion,
          _country.name,
        ].join(', '),
        placeId: d.cityId ?? '',
        lat: d.lat!,
        lng: d.lng!,
      );
    }

    _sect = d.sect;
    _deenLevel = d.deenLevel;
    _praysFive = d.praysFiveDaily;
    _hijabStyle = d.hijabStyle;
    _dietType = d.dietType;
    _smokingHabit = d.smokingHabit;
    _vapingHabit = d.vapingHabit;
    _hookahHabit = d.hookahHabit;
    _beardStyle = d.beardStyle;
    _section = widget.initialSection;
    _originalCountry = _country.iso2;
    _originalIncome = _income = d.incomeBracketId;
    _originalEducation = _educationLabel = d.educationLabel;
    _motherTongue = d.motherTongue;
    _languages = List.of(d.languages ?? const <String>[]);
    _hadPartnerAge = d.preferredAgeMin != null || d.preferredAgeMax != null;
    _familyType = d.familyType;
    _siblingCount = d.siblingCount;
    _parentsStatus = d.parentsStatus;
    _marriageTimeline = d.marriageTimeline;
    _willingToRelocate = d.willingToRelocate;
    _partnerAgeMin = (d.preferredAgeMin ?? 18).clamp(18, 65).toDouble();
    _partnerAgeMax =
        (d.preferredAgeMax ?? 65).clamp(_partnerAgeMin, 65).toDouble();
    _openToDivorced = d.openToDivorced;
    _openToWidowed = d.openToWidowed;
    _openToHasChildren = d.openToWithChildren;
    _openToDiaspora = d.openToDiaspora;
    _interests = List<String>.from(d.interests ?? []);
    _gender = d.gender;
    _initialSnapshot = _editableSnapshot();
  }

  String _editableSnapshot() => [
        _firstNameCtrl.text.trim(),
        _lastNameCtrl.text.trim(),
        _professionCtrl.text.trim(),
        _bioCtrl.text.trim(),
        _sect?.name,
        _deenLevel?.name,
        _praysFive,
        _hijabStyle,
        _dietType,
        _smokingHabit,
        _vapingHabit,
        _hookahHabit,
        _beardStyle,
        _educationLabel,
        _income,
        (_languages.toList()..sort()).join('\u0001'),
        if (!_hadPartnerAge) _partnerAgeEdited,
        _familyType?.name,
        _siblingCount,
        _parentsStatus,
        _marriageTimeline,
        _willingToRelocate,
        _partnerAgeMin.round(),
        _partnerAgeMax.round(),
        _openToDivorced,
        _openToWidowed,
        _openToHasChildren,
        _openToDiaspora,
        _interests.join('\u0001'),
      ].join('\u0000');

  bool get _hasUnsavedChanges =>
      _locationChanged || _editableSnapshot() != _initialSnapshot;

  /// Back arrow, system back and the back gesture all come here when there
  /// are unsaved edits; saving pops directly and is never asked.
  Future<void> _confirmLeave() async {
    if (_leaving || _isSaving) return;
    _leaving = true;
    FocusManager.instance.primaryFocus?.unfocus();
    final discard = await showSilarahDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        scrollable: true,
        title: UiText(context.uiCopy('Discard changes?'),
            style: AppTypography.bodyMedium),
        content: UiText(
          context.uiCopy(
              'Your profile changes have not been saved yet. If you leave now, they will be lost.'),
          style: AppTypography.bodyMuted,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: UiText(context.uiCopy('Keep editing')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: UiText(
              context.uiCopy('Discard'),
              style: AppTypography.button.copyWith(color: AppColors.softCoral),
            ),
          ),
        ],
      ),
    );
    _leaving = false;
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    _firstNameCtrl.dispose();
    _lastNameCtrl.dispose();
    _professionCtrl.dispose();
    _bioCtrl.dispose();
    super.dispose();
  }

  void _selectCountry(CountryInfo country) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (country.iso2 == _country.iso2) return;
    setState(() {
      _country = country;
      _income = country.iso2 == _originalCountry ? _originalIncome : null;
      _region = null;
      _selectedCity = null;
      _initialRegion = null;
      _initialCity = null;
      _locationChanged = true;
    });
  }

  void _selectRegion(RegionResult region) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _region = region;
      _selectedCity = null;
      _initialRegion = null;
      _initialCity = null;
      _locationChanged = true;
    });
  }

  void _selectCity(CityResult city) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selectedCity = city;
      _initialCity = null;
      _locationChanged = true;
    });
  }

  void _clearCity() {
    setState(() {
      _selectedCity = null;
      _initialCity = null;
      _locationChanged = true;
    });
  }

  void _showSaveError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: UiText(
          message,
          style: AppTypography.body.copyWith(
            color: AppColors.readableOn(AppColors.softCoral),
          ),
        ),
        backgroundColor: AppColors.softCoral,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
        ),
      ),
    );
  }

  void _go(ProfileSection section) {
    if (_section == section || _isSaving) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _section = section);
  }

  Future<void> _saveProfile() async {
    if (_isSaving || !_hasUnsavedChanges) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final firstName = _firstNameCtrl.text.trim();
    final lastName = _lastNameCtrl.text.trim();
    if (firstName.isEmpty || lastName.isEmpty) {
      _go(ProfileSection.basics);
      _showSaveError('First and last name are required.');
      return;
    }
    // Contact details belong in chat after a match, never on the profile
    // (they would get around the messaging rules). The server refuses them
    // too (migration 318); this gives the reason before anything is sent.
    for (final (section, text) in [
      (ProfileSection.basics, firstName),
      (ProfileSection.basics, lastName),
      (ProfileSection.education, _professionCtrl.text.trim()),
      (ProfileSection.about, _bioCtrl.text.trim()),
    ]) {
      final problem = ContentFilter.validate(text);
      if (problem != null) {
        _go(section);
        _showSaveError(problem);
        return;
      }
    }
    if (_locationChanged && _selectedCity == null) {
      _go(ProfileSection.basics);
      _showSaveError('Select a city from the verified search results.');
      return;
    }
    setState(() => _isSaving = true);
    HapticFeedback.mediumImpact();

    String? resolvedCityId;
    if (_locationChanged) {
      final resolution = await LocationService.resolveCity(_selectedCity!);
      if (!mounted) return;
      if (!resolution.isSuccess) {
        setState(() => _isSaving = false);
        _go(ProfileSection.basics);
        _showSaveError(
          resolution.errorMessage ??
              'We could not verify that city. Please select it again.',
        );
        return;
      }
      resolvedCityId = resolution.cityId;
    }

    final cubit = context.read<OnboardingCubit>();
    var updated = cubit.currentData.copyWith(
      firstName: firstName,
      lastName: lastName,
      profession: _professionCtrl.text.trim(),
      bio: _bioCtrl.text.trim(),
      sect: _sect,
      deenLevel: _deenLevel,
      praysFiveDaily: _praysFive,
      hijabStyle: _hijabStyle,
      dietType: _dietType,
      smokingHabit: _smokingHabit,
      vapingHabit: _vapingHabit,
      hookahHabit: _hookahHabit,
      beardStyle: _beardStyle,
      educationLabel: _educationLabel,
      educationRank: _educationLabel != _originalEducation
          ? educationRankFor(_educationLabel)
          : null,
      languages: _languages.isEmpty && cubit.currentData.languages == null
          ? null
          : List.of(_languages),
      incomeBracketId: _income,
      incomeVisibility: _income != _originalIncome ? 'hidden' : null,
      familyType: _familyType,
      siblingCount: _siblingCount,
      parentsStatus: _parentsStatus,
      marriageTimeline: _marriageTimeline,
      willingToRelocate: _willingToRelocate,
      preferredAgeMin: _partnerAgeEdited ? _partnerAgeMin.round() : null,
      preferredAgeMax: _partnerAgeEdited ? _partnerAgeMax.round() : null,
      openToDivorced: _openToDivorced,
      openToWidowed: _openToWidowed,
      openToWithChildren: _openToHasChildren,
      openToDiaspora: _openToDiaspora,
      interests: _interests,
    );
    if (_locationChanged) {
      final city = _selectedCity!;
      final stateName = city.state.trim().isNotEmpty
          ? city.state.trim()
          : _region?.name.trim() ?? '';
      final displayCity = stateName.isEmpty
          ? city.city.trim()
          : '${city.city.trim()}, $stateName';
      updated = updated.copyWith(
        cityId: resolvedCityId,
        cityName: displayCity,
        stateName: stateName,
        countryCode: _country.iso2,
        postalCode: city.postalCode,
        lat: city.lat,
        lng: city.lng,
      );
    }

    final saved = await cubit.updateProfile(
      updated,
      locationChanged: _locationChanged,
      clearIncome: _income == null && _originalIncome != null,
      locationOnly: _locationChanged && _editableSnapshot() == _initialSnapshot,
    );
    if (!mounted) return;
    if (!saved) {
      setState(() => _isSaving = false);
      _showSaveError(ProfileWriteService.takeContactDetailsRefusal()
          ? ProfileWriteService.contactDetailsRefusalMessage
          : 'Could not save profile. Please try again.');
      return;
    }

    if (_locationChanged) {
      await context.read<AuthCubit>().setCountryCode(_country.iso2);
      if (!mounted) return;
      final discovery = context.read<DiscoveryFeedCubit>();
      unawaited(discovery.refreshAfterLocationChange());
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(children: [
          Icon(Icons.check_circle_rounded,
              color: AppColors.champagneGold, size: 18),
          const SizedBox(width: AppDimensions.space8),
          UiText(
            context.uiCopy('Profile saved'),
            style: AppTypography.body.copyWith(
              color: AppColors.readableOn(AppColors.surfaceGlassHover),
            ),
          ),
        ]),
        backgroundColor: AppColors.surfaceGlassHover,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
          side: BorderSide(color: AppColors.goldBorder),
        ),
        duration: const Duration(seconds: 2),
      ),
    );
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<OnboardingCubit, OnboardingState>(
      builder: (context, state) {
        return PopScope(
          // Keep the editor mounted until the write and readback finish.
          canPop: !_isSaving && !_hasUnsavedChanges,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            _confirmLeave();
          },
          child: Scaffold(
            backgroundColor: AppColors.obsidianNight,
            appBar: AppBar(
              backgroundColor: AppColors.obsidianNight,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              leading: GestureDetector(
                onTap: () => Navigator.maybePop(context),
                child: Container(
                  margin: const EdgeInsets.all(AppDimensions.space8),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceGlass,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.cardBorder),
                  ),
                  child: Icon(
                    Icons.arrow_back_rounded,
                    semanticLabel: context.uiCopy('Back'),
                    color: AppColors.pearlWhite,
                    size: AppDimensions.iconSizeMedium,
                  ),
                ),
              ),
              title: UiText(context.uiCopy('Edit Profile'),
                  style: AppTypography.screenTitle.copyWith(fontSize: 20)),
            ),
            bottomNavigationBar: SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 14),
                decoration: BoxDecoration(
                  color: AppColors.navBarSurface,
                  border: Border(top: BorderSide(color: AppColors.cardBorder)),
                ),
                child: SilarahPressable(
                  enabled: !_isSaving && _hasUnsavedChanges,
                  onTap: _saveProfile,
                  semanticLabel: context.uiCopy('Save profile changes'),
                  child: AnimatedContainer(
                    duration: AppDimensions.durationTransition,
                    constraints: const BoxConstraints(minHeight: 54),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      gradient: _isSaving
                          ? null
                          : LinearGradient(colors: [
                              AppColors.champagneLight,
                              AppColors.champagneGold,
                            ]),
                      color: _isSaving ? AppColors.surfaceGlassHover : null,
                      borderRadius:
                          BorderRadius.circular(AppDimensions.radiusButton),
                    ),
                    child: _isSaving
                        ? const Center(
                            heightFactor: 1,
                            child: SilarahPulseLoader(size: 26))
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.check_rounded,
                                  color: AppColors.obsidianNight, size: 20),
                              const SizedBox(width: AppDimensions.space8),
                              Flexible(
                                  child: UiText(context.uiCopy('Save changes'),
                                      textAlign: TextAlign.center,
                                      style: AppTypography.button)),
                            ],
                          ),
                  ),
                ),
              ),
            ),
            body: Column(children: [
              _SectionSelector(selected: _section, onSelect: _go),
              Expanded(
                  child: IgnorePointer(
                      ignoring: _isSaving,
                      child: SingleChildScrollView(
                        key: ValueKey(_section),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: const EdgeInsets.fromLTRB(
                          AppDimensions.space24,
                          AppDimensions.space8,
                          AppDimensions.space24,
                          AppDimensions.space40,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_section == ProfileSection.basics) ...[
                              // Photos
                              const _SectionHeader(label: 'Photos'),
                              const SizedBox(height: AppDimensions.space12),
                              _PhotoGrid(
                                onTap: () async {
                                  final onboardingCubit =
                                      context.read<OnboardingCubit>();
                                  final saved =
                                      await Navigator.of(context).push<bool>(
                                    MaterialPageRoute<bool>(
                                      builder: (_) => const PhotoUploadScreen(
                                        returnToPreviousOnSave: true,
                                      ),
                                    ),
                                  );
                                  if (saved == true && mounted) {
                                    try {
                                      await onboardingCubit
                                          .refreshProfileFromDb(force: true);
                                    } catch (_) {
                                      // The photos were saved; the next refresh shows them.
                                    }
                                    if (mounted) setState(() {});
                                  }
                                },
                              ),
                              const SizedBox(height: AppDimensions.space28),

                              // Basic Info
                              const _SectionHeader(label: 'Basic Info'),
                              const SizedBox(height: AppDimensions.space12),
                              _SilarahTextField(
                                label: 'First name',
                                controller: _firstNameCtrl,
                                maxLength: 40,
                                onChanged: (_) => setState(() {}),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _SilarahTextField(
                                label: 'Last name',
                                controller: _lastNameCtrl,
                                maxLength: 40,
                                onChanged: (_) => setState(() {}),
                              ),
                              const SizedBox(height: AppDimensions.space24),
                              _LocationEditor(
                                country: _country,
                                region: _region,
                                selectedCity: _selectedCity,
                                initialRegion: _initialRegion,
                                initialCity: _initialCity,
                                onCountryTap: () {
                                  FocusManager.instance.primaryFocus?.unfocus();
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => CountryPickerScreen(
                                        selected: _country,
                                        onSelected: _selectCountry,
                                      ),
                                    ),
                                  );
                                },
                                onRegionSelected: _selectRegion,
                                onRegionCleared: () => setState(() {
                                  _region = null;
                                  _initialRegion = null;
                                  _selectedCity = null;
                                  _initialCity = null;
                                  _locationChanged = true;
                                }),
                                onCitySelected: _selectCity,
                                onCityCleared: _clearCity,
                              ),
                              const SizedBox(height: AppDimensions.space28),

                              // Islamic Identity
                            ],
                            if (_section == ProfileSection.faith) ...[
                              const SizedBox(height: AppDimensions.space12),
                              _DropdownField(
                                label: 'Sect',
                                value: _sect == null ? null : _sectValue(_sect),
                                options: const [
                                  'sunni',
                                  'shia',
                                  'preferNotToSay',
                                  'other'
                                ],
                                optionLabels: const [
                                  'Sunni',
                                  'Shia',
                                  'Prefer not to say',
                                  'Other'
                                ],
                                onChanged: (v) =>
                                    setState(() => _sect = _parseSect(v)),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _DropdownField(
                                label: 'Deen Level',
                                value: _deenLevel == null
                                    ? null
                                    : _deenLevelValue(_deenLevel),
                                options: const [
                                  'practicing',
                                  'moderate',
                                  'cultural'
                                ],
                                optionLabels: const [
                                  'Practicing',
                                  'Moderate',
                                  'Cultural Muslim'
                                ],
                                onChanged: (v) => setState(
                                    () => _deenLevel = _parseDeenLevel(v)),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _ToggleRow(
                                label: 'Prays five times daily',
                                value: _praysFive,
                                onChanged: (v) =>
                                    setState(() => _praysFive = v),
                              ),
                              // Female-only: hijab dropdown
                              if (_gender == Gender.female) ...[
                                const SizedBox(height: AppDimensions.space12),
                                _DropdownField(
                                  label: 'Hijab style',
                                  value: _hijabStyle,
                                  options: const [
                                    'Always',
                                    'Sometimes',
                                    'No',
                                    'Prefer not to say',
                                  ],
                                  onChanged: (v) =>
                                      setState(() => _hijabStyle = v),
                                ),
                              ],
                              // Male-only: beard toggle
                              if (_gender == Gender.male) ...[
                                const SizedBox(height: AppDimensions.space12),
                                _DropdownField(
                                  label: 'Beard',
                                  value: _beardStyle,
                                  options: const [
                                    'yes',
                                    'no',
                                    'prefer_not_to_say'
                                  ],
                                  optionLabels: const [
                                    'Yes',
                                    'No',
                                    'Prefer not to say'
                                  ],
                                  onChanged: (v) =>
                                      setState(() => _beardStyle = v),
                                ),
                              ],
                              _LifestyleEditor(
                                diet: _dietType,
                                smoking: _smokingHabit,
                                vaping: _vapingHabit,
                                hookah: _hookahHabit,
                                onDiet: (v) => setState(() => _dietType = v),
                                onSmoking: (v) =>
                                    setState(() => _smokingHabit = v),
                                onVaping: (v) =>
                                    setState(() => _vapingHabit = v),
                                onHookah: (v) =>
                                    setState(() => _hookahHabit = v),
                              ),
                            ],
                            if (_section == ProfileSection.about) ...[
                              const SizedBox(height: AppDimensions.space12),
                              _SilarahTextField(
                                label: 'Bio',
                                hint:
                                    'Describe yourself with honesty and dignity.',
                                controller: _bioCtrl,
                                maxLines: 5,
                                maxLength: 300,
                                onChanged: (_) => setState(() {}),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              if (pilotEnabled)
                                TextButton.icon(
                                    icon: const Icon(Icons.edit_note_rounded),
                                    label:
                                        UiText.verbatim(PilotText.bio(context)),
                                    onPressed: () async {
                                      final draft = await showDialog<String>(
                                          context: context,
                                          builder: (_) => const BioHelper());
                                      if (mounted && draft != null) {
                                        setState(() => _bioCtrl.text = draft);
                                      }
                                    }),
                              if (_bioCtrl.text.trim().runes.length < 50)
                                Padding(
                                    padding: const EdgeInsets.only(bottom: 16),
                                    child: UiText(
                                        'Write at least 50 characters to complete your bio.',
                                        style: AppTypography.caption)),
                              _InterestChips(
                                selected: _interests,
                                onChanged: (v) =>
                                    setState(() => _interests = v),
                              ),
                              const SizedBox(height: AppDimensions.space28),

                              // Education & Career
                            ],
                            if (_section == ProfileSection.education) ...[
                              const SizedBox(height: AppDimensions.space12),
                              _DropdownField(
                                label: 'Education Level',
                                value: _educationLabel,
                                options: educationLevels,
                                onChanged: (v) =>
                                    setState(() => _educationLabel = v),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _SilarahTextField(
                                label: 'Profession',
                                hint: 'e.g. Software Engineer',
                                controller: _professionCtrl,
                                maxLength: 80,
                                onChanged: (_) => setState(() {}),
                              ),
                              const SizedBox(height: AppDimensions.space28),

                              // Family
                            ],
                            if (_section == ProfileSection.family) ...[
                              const SizedBox(height: AppDimensions.space12),
                              _DropdownField(
                                label: 'Family Type',
                                value: _familyType == null
                                    ? null
                                    : _familyTypeValue(_familyType),
                                options: const ['nuclear', 'joint', 'extended'],
                                optionLabels: const [
                                  'Nuclear',
                                  'Joint',
                                  'Extended'
                                ],
                                onChanged: (v) => setState(
                                    () => _familyType = _parseFamilyType(v)),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _DropdownField(
                                label: 'Siblings',
                                value: _siblingCount?.toString(),
                                options: List.generate(16, (i) => i.toString()),
                                onChanged: (v) => setState(() =>
                                    _siblingCount = int.tryParse(v ?? '')),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _DropdownField(
                                label: 'Parents\' Status',
                                value: _parentsStatus,
                                options: const [
                                  'Both alive',
                                  'Father passed away',
                                  'Mother passed away',
                                  'Both passed away',
                                ],
                                onChanged: (v) =>
                                    setState(() => _parentsStatus = v),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _DropdownField(
                                label: 'Marriage Timeline',
                                value: _marriageTimeline,
                                options: const [
                                  'asap',
                                  '6_months',
                                  '1_year',
                                  '2_plus_years',
                                  'not_sure'
                                ],
                                optionLabels: const [
                                  'ASAP',
                                  '6 Months',
                                  '1 Year',
                                  '2+ Years',
                                  'Not Sure'
                                ],
                                onChanged: (v) =>
                                    setState(() => _marriageTimeline = v),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _DropdownField(
                                label: 'Willing to Relocate',
                                value: _willingToRelocate,
                                options: const [
                                  'yes',
                                  'no',
                                  'open_to_discussion'
                                ],
                                optionLabels: const [
                                  'Yes',
                                  'No',
                                  'Open to Discussion'
                                ],
                                onChanged: (v) =>
                                    setState(() => _willingToRelocate = v),
                              ),
                              const SizedBox(height: AppDimensions.space28),

                              // Partner Preferences
                            ],
                            if (_section == ProfileSection.partner) ...[
                              const SizedBox(height: AppDimensions.space12),
                              _AgeRangeField(
                                specified: _partnerAgeEdited || _hadPartnerAge,
                                min: _partnerAgeMin,
                                max: _partnerAgeMax,
                                onChanged: (lo, hi) => setState(() {
                                  _partnerAgeEdited = true;
                                  _partnerAgeMin = lo;
                                  _partnerAgeMax = hi;
                                }),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _ToggleRow(
                                label: 'Open to divorced',
                                value: _openToDivorced,
                                onChanged: (v) =>
                                    setState(() => _openToDivorced = v),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _ToggleRow(
                                label: 'Open to widowed',
                                value: _openToWidowed,
                                onChanged: (v) =>
                                    setState(() => _openToWidowed = v),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _ToggleRow(
                                label: 'Open to someone with children',
                                value: _openToHasChildren,
                                onChanged: (v) =>
                                    setState(() => _openToHasChildren = v),
                              ),
                              const SizedBox(height: AppDimensions.space12),
                              _ToggleRow(
                                label: 'Open to members living abroad',
                                value: _openToDiaspora,
                                onChanged: (v) =>
                                    setState(() => _openToDiaspora = v),
                              ),
                            ],
                            if (_section == ProfileSection.income)
                              _IncomeField(
                                  country: _country.iso2,
                                  selected: _income,
                                  onChanged: (id) =>
                                      setState(() => _income = id)),
                            if (_section == ProfileSection.languages)
                              _LanguagePicker(
                                  country: _country.iso2,
                                  motherTongue: _motherTongue,
                                  selected: _languages,
                                  onChanged: (s) => setState(() {
                                        if (!_languages.remove(s)) {
                                          _languages.add(s);
                                        }
                                      })),
                            const SizedBox(height: AppDimensions.space12),
                            if (_section.index + 1 <
                                ProfileSection.values.length)
                              Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: TextButton.icon(
                                    onPressed: () => _go(ProfileSection
                                        .values[_section.index + 1]),
                                    icon: const Icon(
                                        Icons.arrow_forward_rounded,
                                        size: 18),
                                    label: UiText(
                                        ProfileSection
                                            .values[_section.index + 1].label,
                                        style: AppTypography.bodyMedium
                                            .copyWith(
                                                color:
                                                    AppColors.champagneGold)),
                                  )),
                          ],
                        ),
                      ))),
            ]),
          ),
        );
      },
    );
  }

  // Enum helpers
  String _sectValue(Sect? s) {
    switch (s) {
      case Sect.sunni:
        return 'sunni';
      case Sect.shia:
        return 'shia';
      case Sect.preferNotToSay:
        return 'preferNotToSay';
      case Sect.other:
        return 'other';
      case null:
        return 'sunni';
    }
  }

  Sect _parseSect(String? v) {
    switch (v) {
      case 'shia':
        return Sect.shia;
      case 'preferNotToSay':
        return Sect.preferNotToSay;
      case 'other':
        return Sect.other;
      default:
        return Sect.sunni;
    }
  }

  String _deenLevelValue(DeenLevel? d) {
    switch (d) {
      case DeenLevel.moderate:
        return 'moderate';
      case DeenLevel.cultural:
        return 'cultural';
      default:
        return 'practicing';
    }
  }

  DeenLevel _parseDeenLevel(String? v) {
    switch (v) {
      case 'moderate':
        return DeenLevel.moderate;
      case 'cultural':
        return DeenLevel.cultural;
      default:
        return DeenLevel.practicing;
    }
  }

  String _familyTypeValue(FamilyType? f) {
    switch (f) {
      case FamilyType.joint:
        return 'joint';
      case FamilyType.extended:
        return 'extended';
      default:
        return 'nuclear';
    }
  }

  FamilyType _parseFamilyType(String? v) {
    switch (v) {
      case 'joint':
        return FamilyType.joint;
      case 'extended':
        return FamilyType.extended;
      default:
        return FamilyType.nuclear;
    }
  }
}

// Photo Grid (4-slot)
class _PhotoGrid extends StatefulWidget {
  const _PhotoGrid({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_PhotoGrid> createState() => _PhotoGridState();
}

class _PhotoGridState extends State<_PhotoGrid> {
  late final Future<String?> _primaryPhoto =
      ProfilePhotoService.instance.getPrimaryPhotoUrl();

  @override
  Widget build(BuildContext context) {
    return SilarahPressable(
      onTap: widget.onTap,
      child: Container(
        padding: const EdgeInsets.all(AppDimensions.space12),
        decoration: BoxDecoration(
          color: AppColors.surfaceGlass,
          borderRadius: BorderRadius.circular(AppDimensions.radiusCard),
          border: Border.all(color: AppColors.goldBorder),
        ),
        child: Row(
          children: [
            FutureBuilder<String?>(
              future: _primaryPhoto,
              builder: (context, snapshot) => ClipRRect(
                borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
                child: Container(
                  width: 92,
                  height: 116,
                  color: AppColors.surfaceGlassHover,
                  child: snapshot.data != null
                      ? CachedNetworkImage(
                          imageUrl: snapshot.data!,
                          fit: BoxFit.cover,
                          memCacheWidth: 276,
                          maxWidthDiskCache: 384,
                        )
                      : Icon(Icons.add_a_photo_outlined,
                          color: AppColors.champagneGold, size: 30),
                ),
              ),
            ),
            const SizedBox(width: AppDimensions.space16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  UiText(context.uiCopy('Manage your photos'),
                      style: AppTypography.bodyMedium),
                  const SizedBox(height: AppDimensions.space6),
                  UiText(
                    context.uiCopy(
                        'Replace or add photos. Every new upload runs through the safety scan.'),
                    style: AppTypography.caption,
                  ),
                  const SizedBox(height: AppDimensions.space12),
                  Row(
                    children: [
                      Flexible(
                          child: UiText(context.uiCopy('Open photo manager'),
                              style: AppTypography.buttonSecondary)),
                      const SizedBox(width: AppDimensions.space4),
                      Icon(Icons.arrow_forward_rounded,
                          color: AppColors.champagneGold, size: 17),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Section Header
class _SectionSelector extends StatelessWidget {
  const _SectionSelector({required this.selected, required this.onSelect});
  final ProfileSection selected;
  final ValueChanged<ProfileSection> onSelect;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 4, 22, 12),
      child: Material(
        color: AppColors.surfaceElevated,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: AppColors.cardBorder)),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          key: const ValueKey('profile-section-picker'),
          leading: Icon(selected.icon, color: AppColors.champagneGold),
          title: UiText(selected.label, style: AppTypography.bodyMedium),
          subtitle: UiText('Choose a section', style: AppTypography.caption),
          trailing:
              Icon(Icons.unfold_more_rounded, color: AppColors.champagneGold),
          onTap: () async {
            FocusManager.instance.primaryFocus?.unfocus();
            final chosen = await showSilarahBottomSheet<ProfileSection>(
              context: context,
              isScrollControlled: true,
              builder: (sheet) => SafeArea(
                  child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(sheet).height * .83),
                child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
                    children: [
                      Padding(
                          padding: const EdgeInsets.all(12),
                          child: UiText('Profile sections',
                              style: AppTypography.screenTitle
                                  .copyWith(fontSize: 23))),
                      for (final section in ProfileSection.values)
                        ListTile(
                          leading: Icon(section.icon,
                              color: AppColors.champagneGold),
                          title: UiText(section.label,
                              style: AppTypography.bodyMedium),
                          selected: section == selected,
                          selectedTileColor:
                              AppColors.champagneGold.withValues(alpha: .08),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                          trailing: section == selected
                              ? Icon(Icons.check_rounded,
                                  color: AppColors.champagneGold)
                              : null,
                          onTap: () => Navigator.pop(sheet, section),
                        )
                    ]),
              )),
            );
            if (context.mounted && chosen != null) onSelect(chosen);
          },
        ),
      ),
    );
  }
}

class _LanguagePicker extends StatelessWidget {
  const _LanguagePicker(
      {required this.country,
      required this.motherTongue,
      required this.selected,
      required this.onChanged});
  final String country;
  final String? motherTongue;
  final List<String> selected;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext context) {
    final options = <String>{
      if (motherTongue != null && motherTongue!.isNotEmpty) motherTongue!,
      ...?kCountryLanguages[country],
      ...?kCountryLanguages['IN'],
      'Arabic',
      'English',
      'Persian',
      'French',
      'German',
      'Turkish',
      'Malay',
      'Indonesian',
      ...selected,
    };
    return Wrap(spacing: 8, runSpacing: 4, children: [
      for (final name in options)
        FilterChip(
          selected: selected.contains(name),
          label: UiText(name,
              style: AppTypography.body.copyWith(color: AppColors.pearlWhite)),
          selectedColor: AppColors.champagneGold.withValues(alpha: .12),
          checkmarkColor: AppColors.champagneGold,
          backgroundColor: AppColors.surfaceGlass,
          side: BorderSide(
              color: selected.contains(name)
                  ? AppColors.goldBorder
                  : AppColors.cardBorder),
          onSelected: (_) => onChanged(name),
        )
    ]);
  }
}

class _IncomeField extends StatefulWidget {
  const _IncomeField(
      {required this.country, required this.selected, required this.onChanged});
  final String country;
  final int? selected;
  final ValueChanged<int?> onChanged;
  @override
  State<_IncomeField> createState() => _IncomeFieldState();
}

class _IncomeFieldState extends State<_IncomeField> {
  late Future<List<Map<String, dynamic>>> _ranges = _load();
  Future<List<Map<String, dynamic>>> _load() async {
    return SupabaseService.client
        .from('income_brackets')
        .select('id,label_en')
        .eq('country_code', widget.country)
        .order('rank', ascending: true);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(Icons.lock_outline_rounded,
            size: 18, color: AppColors.verifiedTeal),
        const SizedBox(width: 8),
        Expanded(
            child: UiText('Only you can see this on your profile.',
                style: AppTypography.bodyMuted)),
      ]),
      const SizedBox(height: 14),
      FutureBuilder<List<Map<String, dynamic>>>(
          future: _ranges,
          builder: (context, result) {
            if (result.hasError) {
              return OutlinedButton.icon(
                  onPressed: () => setState(() => _ranges = _load()),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const UiText('Try again'));
            }
            if (!result.hasData) {
              return const Center(child: SilarahPulseLoader());
            }
            final ranges = result.data!;
            if (ranges.isEmpty) {
              return UiText.verbatim(l.background_income_subtitle,
                  style: AppTypography.bodyMuted);
            }
            return Column(children: [
              for (final row in ranges)
                ListTile(
                  selected: widget.selected == row['id'],
                  selectedTileColor:
                      AppColors.champagneGold.withValues(alpha: .09),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  title: UiText.verbatim(row['label_en'] as String,
                      style: AppTypography.bodyMedium),
                  trailing: Icon(
                      widget.selected == row['id']
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: widget.selected == row['id']
                          ? AppColors.champagneGold
                          : AppColors.slateMist),
                  onTap: () => widget.onChanged(row['id'] as int),
                ),
            ]);
          }),
      ListTile(
          title: UiText('Prefer not to say', style: AppTypography.bodyMedium),
          selected: widget.selected == null,
          trailing: Icon(
              widget.selected == null
                  ? Icons.check_rounded
                  : Icons.remove_circle_outline_rounded,
              color: AppColors.champagneGold),
          onTap: () => widget.onChanged(null)),
    ]);
  }
}

class _LocationEditor extends StatelessWidget {
  const _LocationEditor({
    required this.country,
    required this.region,
    required this.selectedCity,
    required this.initialRegion,
    required this.initialCity,
    required this.onCountryTap,
    required this.onRegionSelected,
    required this.onRegionCleared,
    required this.onCitySelected,
    required this.onCityCleared,
  });

  final CountryInfo country;
  final RegionResult? region;
  final CityResult? selectedCity;
  final String? initialRegion;
  final String? initialCity;
  final VoidCallback onCountryTap;
  final ValueChanged<RegionResult> onRegionSelected;
  final VoidCallback onRegionCleared;
  final ValueChanged<CityResult> onCitySelected;
  final VoidCallback onCityCleared;

  @override
  Widget build(BuildContext context) {
    final city = selectedCity;
    final countryName = context.uiCopy(country.name);
    final locationLabel = city == null
        ? null
        : [
            city.city,
            if (city.state.trim().isNotEmpty) city.state.trim(),
            countryName,
          ].join(', ');

    return Container(
      padding: const EdgeInsets.all(AppDimensions.space16),
      decoration: BoxDecoration(
        color: AppColors.surfaceGlass,
        borderRadius: BorderRadius.circular(AppDimensions.radiusCard),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.goldGlow,
                ),
                child: Icon(
                  Icons.location_on_outlined,
                  color: AppColors.champagneGold,
                  size: 20,
                ),
              ),
              const SizedBox(width: AppDimensions.space12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    UiText(
                      context.uiCopy('Discovery location'),
                      style: AppTypography.bodyMedium.copyWith(
                        color: AppColors.pearlWhite,
                      ),
                    ),
                    const SizedBox(height: 3),
                    UiText(
                      context.uiCopy(
                          'Members can find your profile by this location. Discover starts across India.'),
                      style: AppTypography.caption.copyWith(height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimensions.space20),
          UiText(context.uiCopy('COUNTRY'), style: AppTypography.sectionLabel),
          const SizedBox(height: AppDimensions.space8),
          Semantics(
            button: true,
            label: context.uiChangeCountry(countryName),
            child: InkWell(
              onTap: onCountryTap,
              borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    UiText(country.flag, style: const TextStyle(fontSize: 24)),
                    const SizedBox(width: AppDimensions.space12),
                    Expanded(
                      child: UiText.verbatim(countryName,
                          style: AppTypography.body),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: AppColors.champagneGold,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Divider(height: AppDimensions.space24),
          UiText(context.uiCopy('STATE / REGION'),
              style: AppTypography.sectionLabel),
          const SizedBox(height: AppDimensions.space8),
          RegionSearchField(
            key: ValueKey('edit_region_${country.iso2}'),
            countryCode: country.iso2,
            initialValue: initialRegion,
            hint: 'Optional — narrow city results',
            onSelected: onRegionSelected,
            onCleared: onRegionCleared,
          ),
          const SizedBox(height: AppDimensions.space16),
          UiText(context.uiCopy('CITY'), style: AppTypography.sectionLabel),
          const SizedBox(height: AppDimensions.space8),
          CitySearchField(
            key: ValueKey('edit_city_${country.iso2}_${region?.name ?? ''}'),
            countryCode: country.iso2,
            regionName: region?.name,
            initialValue: initialCity,
            hint: region == null
                ? 'Search your city or area'
                : context.uiCopyWith(
                    'Search city in {region}', {'region': region!.name}),
            onSelected: onCitySelected,
            onCleared: onCityCleared,
          ),
          AnimatedSwitcher(
            duration: AppDimensions.durationTransition,
            child: locationLabel == null
                ? Padding(
                    key: const ValueKey('location-guidance'),
                    padding: const EdgeInsets.only(top: AppDimensions.space10),
                    child: UiText(
                      context.uiCopy(
                          'Choose a verified result so distance matching stays accurate.'),
                      style: AppTypography.caption,
                    ),
                  )
                : Padding(
                    key: ValueKey(locationLabel),
                    padding: const EdgeInsets.only(top: AppDimensions.space12),
                    child: Row(
                      children: [
                        Icon(
                          Icons.verified_rounded,
                          color: AppColors.verifiedTeal,
                          size: 17,
                        ),
                        const SizedBox(width: AppDimensions.space8),
                        Expanded(
                          child: UiText(
                            context.uiCopyWith('Matching from {location}',
                                {'location': locationLabel}),
                            style: AppTypography.caption.copyWith(
                              color: AppColors.verifiedTeal,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final icon = switch (label) {
      'Photos' => Icons.photo_library_outlined,
      'Basic Info' => Icons.person_outline_rounded,
      'Islamic Identity' => Icons.mosque_outlined,
      'About' => Icons.format_quote_rounded,
      'Education & Career' => Icons.school_outlined,
      'Family' => Icons.family_restroom_rounded,
      _ => Icons.favorite_border_rounded,
    };
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: AppColors.champagneGold.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(icon, color: AppColors.champagneGold, size: 18),
        ),
        const SizedBox(width: AppDimensions.space10),
        Flexible(
            flex: 4, child: UiText(label, style: AppTypography.bodyMedium)),
        const SizedBox(width: AppDimensions.space12),
        Expanded(child: Divider(color: AppColors.divider, height: 1)),
      ],
    );
  }
}

// SILARAH Text Field
class _SilarahTextField extends StatefulWidget {
  const _SilarahTextField({
    required this.label,
    required this.controller,
    required this.onChanged,
    this.hint,
    this.maxLines = 1,
    this.maxLength,
  });
  final String label;
  final TextEditingController controller;
  final String? hint;
  final int maxLines;
  final int? maxLength;
  final ValueChanged<String> onChanged;

  @override
  State<_SilarahTextField> createState() => _SilarahTextFieldState();
}

class _SilarahTextFieldState extends State<_SilarahTextField> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        UiText(widget.label, style: AppTypography.inputLabel),
        const SizedBox(height: AppDimensions.space6),
        Focus(
          onFocusChange: (f) => setState(() => _focused = f),
          child: SilarahFieldFrame(
            focused: _focused,
            minHeight: widget.maxLines > 1
                ? AppDimensions.inputHeight + AppDimensions.space40
                : AppDimensions.inputHeight,
            child: TextField(
              controller: widget.controller,
              maxLines: widget.maxLines,
              maxLength: widget.maxLength,
              style: AppTypography.inputText,
              onChanged: widget.onChanged,
              decoration: InputDecoration(
                hintText:
                    widget.hint == null ? null : context.uiCopy(widget.hint!),
                hintStyle: AppTypography.inputLabel,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                filled: false,
                fillColor: Colors.transparent,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppDimensions.space16,
                  vertical: AppDimensions.space16,
                ),
                counterStyle: AppTypography.caption,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// Dropdown Field
class _DropdownField extends StatelessWidget {
  const _DropdownField({
    required this.label,
    required this.value,
    required this.options,
    this.optionLabels,
    required this.onChanged,
  });
  final String label;
  final String? value;
  final List<String> options;
  final List<String>? optionLabels;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final choices = [
      ...options,
      if (value != null && value!.isNotEmpty && !options.contains(value)) value!
    ];
    final safeValue = choices.contains(value) ? value : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        UiText(label, style: AppTypography.inputLabel),
        const SizedBox(height: AppDimensions.space6),
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimensions.space16,
            vertical: AppDimensions.space2,
          ),
          decoration: BoxDecoration(
            color: AppColors.surfaceGlass,
            borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
            border: Border.all(color: AppColors.cardBorder),
          ),
          child: DropdownButtonFormField<String>(
            initialValue: safeValue,
            key: ValueKey((label, safeValue)),
            hint: UiText('Not set', style: AppTypography.bodyMuted),
            itemHeight: null,
            style: AppTypography.inputText,
            dropdownColor: AppColors.surfaceElevated,
            isExpanded: true,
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
            icon: Icon(
              Icons.expand_more_rounded,
              color: AppColors.slateMist,
            ),
            items: List.generate(choices.length, (i) {
              final val = choices[i];
              final lbl = optionLabels != null && i < optionLabels!.length
                  ? optionLabels![i]
                  : val;
              return DropdownMenuItem(
                value: val,
                child: UiText(
                  lbl,
                  style: AppTypography.body,
                  overflow: TextOverflow.ellipsis,
                ),
              );
            }),
            onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

// Toggle Row
class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final bool? value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      UiText(label, style: AppTypography.inputLabel),
      const SizedBox(height: 6),
      Wrap(spacing: 10, runSpacing: 4, children: [
        for (final choice in [true, false])
          ChoiceChip(
              label: UiText.verbatim(
                  choice ? l.family_children_yes : l.family_children_no,
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.pearlWhite)),
              selected: value == choice,
              checkmarkColor: AppColors.champagneGold,
              selectedColor: AppColors.champagneGold.withValues(alpha: .12),
              backgroundColor: AppColors.surfaceGlass,
              side: BorderSide(
                  color: value == choice
                      ? AppColors.goldBorder
                      : AppColors.cardBorder),
              onSelected: (_) => onChanged(choice)),
      ])
    ]);
  }
}

class _AgeRangeField extends StatelessWidget {
  const _AgeRangeField({
    required this.specified,
    required this.min,
    required this.max,
    required this.onChanged,
  });
  final bool specified;
  final double min;
  final double max;
  final void Function(double lo, double hi) onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppDimensions.space16,
        AppDimensions.space12,
        AppDimensions.space16,
        AppDimensions.space4,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceGlass,
        borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                  child: UiText(context.uiCopy('Partner age range'),
                      style: AppTypography.body)),
              const SizedBox(width: AppDimensions.space8),
              Flexible(
                  child: UiText(
                specified
                    ? context.uiAgeRange(min.round(), max.round())
                    : context.uiCopy('No limits set'),
                textAlign: TextAlign.end,
                style: AppTypography.bodyMedium.copyWith(
                  color: AppColors.champagneGold,
                ),
              )),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: AppColors.champagneGold,
              inactiveTrackColor: AppColors.progressBarBase,
              thumbColor: AppColors.champagneGold,
              overlayColor: AppColors.champagneGold.withValues(alpha: 0.15),
              rangeThumbShape:
                  const RoundRangeSliderThumbShape(enabledThumbRadius: 8),
            ),
            child: RangeSlider(
              values: RangeValues(min, max),
              min: 18,
              max: 65,
              divisions: 47,
              onChanged: (rv) => onChanged(rv.start, rv.end),
            ),
          ),
        ],
      ),
    );
  }
}

// Interest Chips
const _kAllInterests = <String>[
  'Reading',
  'Travel',
  'Cooking',
  'Fitness',
  'Photography',
  'Technology',
  'Art',
  'Music',
  'Hiking',
  'Languages',
  'Calligraphy',
  'Poetry',
  'Finance',
  'Medicine',
  'Education',
  'Design',
  'Architecture',
  'Yoga',
  'Running',
  'Gaming',
];

class _InterestChips extends StatelessWidget {
  const _InterestChips({
    required this.selected,
    required this.onChanged,
  });
  final List<String> selected;
  final ValueChanged<List<String>> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        UiText(context.uiCopy('Interests (up to 6)'),
            style: AppTypography.sectionLabel),
        const SizedBox(height: AppDimensions.space8),
        Wrap(
          spacing: AppDimensions.space8,
          runSpacing: AppDimensions.space8,
          children: _kAllInterests.map((interest) {
            final isOn = selected.contains(interest);
            return GestureDetector(
              onTap: () {
                final next = List<String>.from(selected);
                if (isOn) {
                  next.remove(interest);
                } else {
                  if (next.length >= 6) return;
                  next.add(interest);
                }
                onChanged(next);
              },
              child: AnimatedContainer(
                duration: AppDimensions.durationTransition,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimensions.space12,
                  vertical: AppDimensions.space6,
                ),
                decoration: BoxDecoration(
                  color: isOn
                      ? AppColors.champagneGold.withValues(alpha: 0.12)
                      : AppColors.surfaceGlass,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color:
                        isOn ? AppColors.champagneGold : AppColors.cardBorder,
                    width: isOn
                        ? AppDimensions.borderFocus
                        : AppDimensions.borderThin,
                  ),
                ),
                child: UiText(
                  interest,
                  style: AppTypography.caption.copyWith(
                    color:
                        isOn ? AppColors.champagneGold : AppColors.pearlWhite,
                    fontWeight: isOn ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
        if (selected.length >= 6)
          Padding(
            padding: const EdgeInsets.only(top: AppDimensions.space8),
            child: UiText(
              context.uiCopy('Maximum 6 interests selected.'),
              style: AppTypography.caption.copyWith(
                color: AppColors.champagneGold,
              ),
            ),
          ),
      ],
    );
  }
}

/// Keep the original wire values, including null when no answer was given.
class _LifestyleEditor extends StatelessWidget {
  const _LifestyleEditor(
      {required this.diet,
      required this.smoking,
      required this.vaping,
      required this.hookah,
      required this.onDiet,
      required this.onSmoking,
      required this.onVaping,
      required this.onHookah});
  final String? diet, smoking, vaping, hookah;
  final ValueChanged<String?> onDiet, onSmoking, onVaping, onHookah;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 22),
      UiText.verbatim(l.onboarding_label_lifestyleDiet,
          style: AppTypography.bodyMedium),
      const SizedBox(height: 12),
      _DropdownField(
          label: l.onboarding_label_diet,
          value: diet,
          options: const [
            'zabiha_strict',
            'halal_only',
            'eats_anything',
            'vegetarian',
            'vegan'
          ],
          optionLabels: [
            l.onboarding_diet_zabihaStrict,
            l.onboarding_diet_halalOnly,
            l.onboarding_diet_eatsAnything,
            l.onboarding_diet_vegetarian,
            l.onboarding_diet_vegan
          ],
          onChanged: onDiet),
      for (final row in [
        (l.onboarding_label_smoking, smoking, onSmoking),
        (l.onboarding_label_vaping, vaping, onVaping),
        (l.onboarding_label_hookah, hookah, onHookah)
      ]) ...[
        const SizedBox(height: 12),
        _DropdownField(
            label: row.$1,
            value: row.$2,
            options: const [
              'Never',
              'Occasionally',
              'Frequently',
              'Prefer not to say'
            ],
            optionLabels: [
              l.onboarding_habit_never,
              l.onboarding_habit_occasionally,
              l.onboarding_habit_frequently,
              l.onboarding_habit_preferNotToSay
            ],
            onChanged: row.$3)
      ]
    ]);
  }
}
