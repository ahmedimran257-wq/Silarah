// SILARAH - Islamic Identity Screen (fast-start step 4)
// Keep sign-up focused. Optional lifestyle answers live in Edit Profile.
import 'package:silarah/l10n/ui_copy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:silarah/l10n/generated/app_localizations.dart';
import '../../../core/cubits/onboarding/onboarding_cubit.dart';
import '../../../core/cubits/onboarding/onboarding_state.dart';
import '../../../core/models/onboarding_data.dart';
import '../../../core/onboarding/onboarding_flow.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/copy_engine.dart';
import '../../../core/utils/validation_snackbar.dart';
import '../widgets/onboarding_scaffold.dart';
import '../widgets/step_header.dart';

class IslamicIdentityScreen extends StatefulWidget {
  const IslamicIdentityScreen({super.key});
  @override
  State<IslamicIdentityScreen> createState() => _IslamicIdentityScreenState();
}

class _IslamicIdentityScreenState extends State<IslamicIdentityScreen> {
  Sect? _sect;
  String? _subSect;
  DeenLevel? _deenLevel;
  bool? _praysFive;
  String? _hijab;
  String?
      _beardStyle; // 'yes','no','prefer_not_to_say' — maps to profiles.beard
  String? _religiousLeadership; // male-only
  String? _isRevert;

  @override
  void initState() {
    super.initState();
    final data = context.read<OnboardingCubit>().currentData;
    _sect = data.sect;
    _subSect = data.subSect;
    _deenLevel = data.deenLevel;
    _praysFive = data.praysFiveDaily;
    _hijab = data.hijabStyle;
    _beardStyle = data.beardStyle;
    _religiousLeadership = data.religiousLeadership;
    _isRevert = data.isRevert;
  }

  /// Country-aware sub-sects: returns expanded list based on user's country.
  List<String> get _subSects {
    final code = context.read<OnboardingCubit>().currentData.countryCode ?? '';
    // Common madhabs — universal across all Sunni regions
    const common = ['Hanafi', 'Shafi\'i', 'Maliki', 'Hanbali'];

    // Regional Sunni movements / schools
    const southAsia = [
      'Deobandi',
      'Barelvi',
      'Ahle Hadith',
      'Salafi',
      'Tablighi Jamaat',
      'Jamaat-e-Islami',
      'Ahle Sunnat',
      'Minhaj-ul-Quran',
      'Dawat-e-Islami',
      'Ahl-e-Quran',
      'Jamiat Ulema-e-Hind',
      'Sufi (Chishti)',
      'Sufi (Qadri)',
      'Sufi (Naqshbandi)',
      'Sufi (Suhrawardi)',
      'Sufi (Sabiri)',
    ];
    const mena = [
      'Salafi',
      'Ash\'ari',
      'Maturidi',
      'Athari',
      'Sufi (Qadri)',
      'Sufi (Naqshbandi)',
      'Sufi (Shadhili)',
      'Sufi (Rifai)',
      'Sufi (Badawi)',
      'Ibadi',
      'Zahiri',
      'Muslim Brotherhood',
      'Tabligh',
    ];
    const turkey = [
      'Maturidi',
      'Ash\'ari',
      'Sufi (Naqshbandi)',
      'Sufi (Mevlevi)',
      'Sufi (Qadri)',
      'Sufi (Halveti)',
      'Gülen Movement',
      'Süleymancı',
      'İsmailağa',
      'Diyanet',
      'Salafi',
    ];
    const seAsia = [
      'Nahdlatul Ulama',
      'Muhammadiyah',
      'Salafi',
      'Tabligh',
      'Persis',
      'Al-Irsyad',
      'Sufi (Qadri)',
      'Sufi (Naqshbandi)',
      'LDII',
      'Hidayatullah',
    ];
    const africa = [
      'Tijaniyyah',
      'Mouridiyyah',
      'Qadiriyyah',
      'Salafi',
      'Izala',
      'Sanusiyyah',
      'Sufi (Shadhili)',
      'Sufi (Darqawi)',
      'Tablighi Jamaat',
      'Ahmadiyya Muslim',
    ];
    const centralAsia = [
      'Maturidi',
      'Sufi (Naqshbandi)',
      'Sufi (Yasawi)',
      'Sufi (Qadri)',
      'Salafi',
      'Tabligh',
      'Hanafi (traditional)',
      'Jadidism',
    ];
    const balkans = [
      'Maturidi',
      'Ash\'ari',
      'Sufi (Naqshbandi)',
      'Sufi (Bektashi)',
      'Sufi (Halveti)',
      'Sufi (Qadri)',
      'Sufi (Rifai)',
      'Salafi',
      'Tabligh',
    ];
    const western = [
      'Salafi',
      'Sufi',
      'Ash\'ari',
      'Maturidi',
      'Athari',
      'Tablighi Jamaat',
      'Muslim Brotherhood',
      'Progressive Muslim',
      'Traditional Sunni',
    ];

    // Shia sub-sects
    const shia = [
      'Ithna Ashari (Twelver)',
      'Usuli',
      'Akhbari',
      'Ismaili (Nizari)',
      'Ismaili (Mustali)',
      'Bohra (Dawoodi)',
      'Bohra (Sulaymani)',
      'Bohra (Alavi)',
      'Zaydi',
      'Jafari',
      'Alawi / Alevi',
      'Druze',
    ];

    final extras = <String>{};
    switch (code.toUpperCase()) {
      case 'PK':
      case 'IN':
      case 'BD':
      case 'LK':
      case 'AF':
      case 'NP':
        extras.addAll(southAsia);
      case 'SA':
      case 'AE':
      case 'QA':
      case 'KW':
      case 'BH':
      case 'OM':
      case 'EG':
      case 'JO':
      case 'LB':
      case 'SY':
      case 'IQ':
      case 'YE':
      case 'DZ':
      case 'MA':
      case 'TN':
      case 'LY':
      case 'SD':
      case 'IR':
      case 'PS':
        extras.addAll(mena);
      case 'TR':
        extras.addAll(turkey);
      case 'ID':
      case 'MY':
      case 'BN':
      case 'SG':
      case 'PH':
      case 'TH':
      case 'MM':
        extras.addAll(seAsia);
      case 'NG':
      case 'GH':
      case 'SN':
      case 'ML':
      case 'NE':
      case 'SO':
      case 'KE':
      case 'TZ':
      case 'ET':
      case 'ZA':
        extras.addAll(africa);
      case 'UZ':
      case 'TJ':
      case 'KZ':
      case 'KG':
      case 'TM':
      case 'AZ':
        extras.addAll(centralAsia);
      case 'BA':
      case 'XK':
      case 'AL':
      case 'MK':
        extras.addAll(balkans);
      case 'GB':
      case 'US':
      case 'CA':
      case 'AU':
      case 'NZ':
      case 'DE':
      case 'FR':
      case 'NL':
      case 'BE':
      case 'SE':
      case 'NO':
      case 'IE':
      case 'IT':
      case 'ES':
      case 'RU':
        extras.addAll(western);
      default:
        extras.addAll(western);
    }

    // If Shia selected, show shia sub-sects instead
    if (_sect == Sect.shia) return [...shia, 'Other', 'Prefer not to say'];

    return [...common, ...extras, 'Other', 'Prefer not to say'];
  }

  static const _hijabOptions = [
    'Always',
    'Sometimes',
    'No',
    'Prefer not to say'
  ];
  List<String> get _missingFields =>
      OnboardingFlow.missingIslamicIdentityFields(
        deenLevel: _deenLevel,
        praysFiveDaily: _praysFive,
      );

  bool get _canProceed => _missingFields.isEmpty;

  void _showValidation() => showValidationSnackbar(context, _missingFields);

  Gender? get _gender => context.read<OnboardingCubit>().currentData.gender;

  String get _relation =>
      context.read<OnboardingCubit>().currentData.profileCreatorRelation ??
      'self';

  void _dismissKeyboard() => FocusManager.instance.primaryFocus?.unfocus();

  Future<void> _advance() async {
    _dismissKeyboard();
    if (!_canProceed) {
      _showValidation();
      return;
    }
    final data = context.read<OnboardingCubit>().currentData.copyWith(
          sect: _sect,
          subSect: _subSect,
          deenLevel: _deenLevel,
          praysFiveDaily: _praysFive,
          hijabStyle: _hijab,
          beardStyle: _beardStyle,
          religiousLeadership: _religiousLeadership,
          isRevert: _isRevert,
        );
    await context.read<OnboardingCubit>().saveAndAdvance(data);
  }

  String _getLocalizedSubSect(AppLocalizations l10n, String raw) {
    switch (raw) {
      case 'Other':
        return l10n.lang_other;
      case 'Prefer not to say':
        return l10n.onboarding_label_preferNotToSay;
    }
    // Madhhab names are proper names and retain their canonical spelling.
    return raw;
  }

  String _getLocalizedHijab(AppLocalizations l10n, String raw) {
    switch (raw) {
      case 'Always':
        return l10n.onboarding_hijab_always;
      case 'Sometimes':
        return l10n.onboarding_hijab_sometimes;
      case 'No':
        return l10n.onboarding_hijab_no;
      case 'Prefer not to say':
        return l10n.onboarding_label_preferNotToSay;
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final deenTooltips = {
      l10n.onboarding_label_practicing: l10n.onboarding_tooltip_practicing,
      l10n.onboarding_label_moderate: l10n.onboarding_tooltip_moderate,
      l10n.onboarding_label_cultural: l10n.onboarding_tooltip_cultural,
    };

    return BlocBuilder<OnboardingCubit, OnboardingState>(
      builder: (context, state) {
        final isLoading = state is OnboardingLoading;
        return OnboardingScaffold(
          ctaLabel: l10n.legal_button_continue,
          onCta: _advance,
          isCtaEnabled: _canProceed,
          isCtaLoading: isLoading,
          onCtaDisabledTap: _showValidation,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: AppDimensions.space32),
              StepHeader(
                  title: l10n.onboarding_islamicIdentity_title,
                  subtitle: l10n.onboarding_islamicIdentity_subtitle),
              const SizedBox(height: AppDimensions.space32),

              _SectionTitle(l10n.onboarding_label_sect.toUpperCase()),
              const SizedBox(height: AppDimensions.space12),
              _ChipGroup<Sect>(
                options: const [
                  Sect.sunni,
                  Sect.shia,
                  Sect.preferNotToSay,
                  Sect.other
                ],
                selected: _sect,
                label: (s) {
                  switch (s) {
                    case Sect.sunni:
                      return l10n.onboarding_label_sunni;
                    case Sect.shia:
                      return l10n.onboarding_label_shia;
                    case Sect.preferNotToSay:
                      return l10n.onboarding_label_preferNotToSay;
                    case Sect.other:
                      return l10n.lang_other;
                  }
                },
                onSelected: (s) => setState(() {
                  _sect = s;
                  _subSect = null;
                }),
              ),
              const SizedBox(height: AppDimensions.space20),
              // Grows smoothly so the questions below slide instead of
              // jumping under the member's finger.
              AnimatedSize(
                duration: AppDimensions.durationTransition,
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: _sect == Sect.sunni || _sect == Sect.shia
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _SectionTitle(
                              l10n.onboarding_label_subSect.toUpperCase()),
                          const SizedBox(height: AppDimensions.space12),
                          Wrap(
                            spacing: AppDimensions.space8,
                            runSpacing: AppDimensions.space8,
                            children: _subSects
                                .map((s) => _SelectChip(
                                      label: _getLocalizedSubSect(l10n, s),
                                      isSelected: _subSect == s,
                                      onTap: () => setState(() =>
                                          _subSect = _subSect == s ? null : s),
                                    ))
                                .toList(),
                          ),
                          const SizedBox(height: AppDimensions.space20),
                        ],
                      )
                    : const SizedBox(width: double.infinity),
              ),

              // REVERT / CONVERT STATUS
              _SectionTitle(l10n.onboarding_label_revert.toUpperCase()),
              const SizedBox(height: AppDimensions.space4),
              UiText(l10n.onboarding_label_revertQuestion,
                  style: AppTypography.caption),
              const SizedBox(height: AppDimensions.space12),
              Wrap(
                spacing: AppDimensions.space8,
                runSpacing: AppDimensions.space8,
                children: {
                  'yes': l10n.family_children_yes,
                  'no': l10n.family_children_no,
                  'prefer_not_to_say': l10n.onboarding_label_preferNotToSay,
                }
                    .entries
                    .map((e) => _SelectChip(
                          label: e.value,
                          isSelected: _isRevert == e.key,
                          onTap: () => setState(() => _isRevert = e.key),
                        ))
                    .toList(),
              ),
              const SizedBox(height: AppDimensions.space20),

              _SectionTitle(l10n.onboarding_label_deenLevel.toUpperCase()),
              const SizedBox(height: AppDimensions.space12),
              Column(
                children: DeenLevel.values.map((d) {
                  final label = _deenLabel(l10n, d);
                  return Padding(
                    padding:
                        const EdgeInsets.only(bottom: AppDimensions.space8),
                    child: _DeenCard(
                      label: label,
                      tooltip: deenTooltips[label] ?? '',
                      isSelected: _deenLevel == d,
                      onTap: () => setState(() => _deenLevel = d),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: AppDimensions.space20),

              _SectionTitle(
                  CopyEngine.prayerQuestion(l10n, _relation).toUpperCase()),
              const SizedBox(height: AppDimensions.space12),
              Row(children: [
                Expanded(
                    child: _TogglePill(
                        label: l10n.family_children_yes,
                        isSelected: _praysFive == true,
                        onTap: () => setState(() => _praysFive = true))),
                const SizedBox(width: AppDimensions.space12),
                Expanded(
                    child: _TogglePill(
                        label: l10n.family_children_no,
                        isSelected: _praysFive == false,
                        onTap: () => setState(() => _praysFive = false))),
              ]),

              if (_gender == Gender.female) ...[
                const SizedBox(height: AppDimensions.space20),
                _SectionTitle(
                    CopyEngine.hijabQuestion(l10n, _relation, 'female')
                        .toUpperCase()),
                const SizedBox(height: AppDimensions.space12),
                Wrap(
                  spacing: AppDimensions.space8,
                  runSpacing: AppDimensions.space8,
                  children: _hijabOptions
                      .map((o) => _SelectChip(
                            label: _getLocalizedHijab(l10n, o),
                            isSelected: _hijab == o,
                            onTap: () =>
                                setState(() => _hijab = _hijab == o ? null : o),
                          ))
                      .toList(),
                ),
              ],

              if (_gender == Gender.male) ...[
                const SizedBox(height: AppDimensions.space20),
                _SectionTitle(
                    CopyEngine.beardQuestion(l10n, _relation).toUpperCase()),
                const SizedBox(height: AppDimensions.space12),
                Wrap(
                  spacing: AppDimensions.space8,
                  runSpacing: AppDimensions.space8,
                  children: {
                    'yes': l10n.family_children_yes,
                    'no': l10n.family_children_no,
                    'prefer_not_to_say': l10n.onboarding_label_preferNotToSay,
                  }
                      .entries
                      .map((e) => _SelectChip(
                            label: e.value,
                            isSelected: _beardStyle == e.key,
                            onTap: () => setState(() => _beardStyle = e.key),
                          ))
                      .toList(),
                ),
                const SizedBox(height: AppDimensions.space20),
                _SectionTitle(l10n.onboarding_label_leadership.toUpperCase()),
                const SizedBox(height: AppDimensions.space4),
                UiText(l10n.onboarding_label_leadershipQuestion,
                    style: AppTypography.caption),
                const SizedBox(height: AppDimensions.space12),
                Wrap(
                  spacing: AppDimensions.space8,
                  runSpacing: AppDimensions.space8,
                  children: {
                    'leads_prayer': l10n.onboarding_leadership_leads,
                    'learning': l10n.onboarding_leadership_learning,
                    'not_yet': l10n.onboarding_leadership_notYet,
                    'prefer_not_to_say': l10n.onboarding_label_preferNotToSay,
                  }
                      .entries
                      .map((e) => _SelectChip(
                            label: e.value,
                            isSelected: _religiousLeadership == e.key,
                            onTap: () =>
                                setState(() => _religiousLeadership = e.key),
                          ))
                      .toList(),
                ),
              ],

              const SizedBox(height: AppDimensions.space32),
            ],
          ),
        );
      },
    );
  }

  String _deenLabel(AppLocalizations l10n, DeenLevel d) {
    switch (d) {
      case DeenLevel.practicing:
        return l10n.onboarding_label_practicing;
      case DeenLevel.moderate:
        return l10n.onboarding_label_moderate;
      case DeenLevel.cultural:
        return l10n.onboarding_label_cultural;
    }
  }
}

// Shared sub-widgets
class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) =>
      UiText(text, style: AppTypography.sectionLabel);
}

class _ChipGroup<T> extends StatelessWidget {
  const _ChipGroup(
      {required this.options,
      required this.selected,
      required this.label,
      required this.onSelected});
  final List<T> options;
  final T? selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;
  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppDimensions.space8,
      runSpacing: AppDimensions.space8,
      children: options
          .map((o) => _SelectChip(
                label: label(o),
                isSelected: selected == o,
                onTap: () => onSelected(o),
              ))
          .toList(),
    );
  }
}

class _SelectChip extends StatelessWidget {
  const _SelectChip(
      {required this.label, required this.isSelected, required this.onTap});
  final String label;
  final bool isSelected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        FocusManager.instance.primaryFocus?.unfocus();
        onTap();
      },
      child: AnimatedContainer(
        duration: AppDimensions.durationTransition,
        padding: const EdgeInsets.symmetric(
            horizontal: AppDimensions.space16, vertical: AppDimensions.space10),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.champagneGold.withValues(alpha: 0.12)
              : AppColors.surfaceGlass,
          borderRadius: BorderRadius.circular(AppDimensions.radiusChip),
          border: Border.all(
            color: isSelected ? AppColors.champagneGold : AppColors.cardBorder,
            width: AppDimensions.borderThin,
          ),
        ),
        child: UiText(label,
            style: AppTypography.chipLabel.copyWith(
              color:
                  isSelected ? AppColors.champagneGold : AppColors.pearlWhite,
            )),
      ),
    );
  }
}

class _DeenCard extends StatelessWidget {
  const _DeenCard(
      {required this.label,
      required this.tooltip,
      required this.isSelected,
      required this.onTap});
  final String label;
  final String tooltip;
  final bool isSelected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        FocusManager.instance.primaryFocus?.unfocus();
        onTap();
      },
      child: AnimatedContainer(
        duration: AppDimensions.durationTransition,
        padding: const EdgeInsets.all(AppDimensions.space16),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.champagneGold.withValues(alpha: 0.08)
              : AppColors.surfaceGlass,
          borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
          border: Border.all(
            color: isSelected ? AppColors.champagneGold : AppColors.cardBorder,
            width: AppDimensions.borderThin,
          ),
        ),
        child: Row(children: [
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                UiText(label,
                    style: AppTypography.bodyMedium.copyWith(
                        color: isSelected
                            ? AppColors.champagneGold
                            : AppColors.pearlWhite)),
                const SizedBox(height: AppDimensions.space4),
                UiText(tooltip, style: AppTypography.caption),
              ])),
          if (isSelected)
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                  color: AppColors.champagneGold, shape: BoxShape.circle),
              child: Icon(Icons.check_rounded,
                  color: AppColors.obsidianNight, size: 14),
            ),
        ]),
      ),
    );
  }
}

class _TogglePill extends StatelessWidget {
  const _TogglePill(
      {required this.label, required this.isSelected, required this.onTap});
  final String label;
  final bool isSelected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        FocusManager.instance.primaryFocus?.unfocus();
        onTap();
      },
      child: AnimatedContainer(
        duration: AppDimensions.durationTransition,
        height: AppDimensions.buttonHeightSmall,
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.champagneGold.withValues(alpha: 0.1)
              : AppColors.surfaceGlass,
          borderRadius: BorderRadius.circular(AppDimensions.radiusButton),
          border: Border.all(
            color: isSelected ? AppColors.champagneGold : AppColors.cardBorder,
            width: AppDimensions.borderThin,
          ),
        ),
        child: Center(
            child: UiText(label,
                style: AppTypography.bodyMedium.copyWith(
                  color: isSelected
                      ? AppColors.champagneGold
                      : AppColors.pearlWhite,
                ))),
      ),
    );
  }
}

// Expose _SelectChip and _TogglePill for reuse
