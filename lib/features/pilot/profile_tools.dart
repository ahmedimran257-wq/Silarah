import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/models/onboarding_data.dart';
import '../../core/utils/content_filter.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../l10n/ui_copy.dart';
import 'pilot_copy.dart';

enum PhotoAudience { owner, visitor, mutual, granted }

bool photoVisibleTo(String privacy, PhotoAudience viewer) =>
    viewer == PhotoAudience.owner ||
    privacy == 'public' ||
    (privacy == 'mutual_only' &&
        (viewer == PhotoAudience.mutual || viewer == PhotoAudience.granted)) ||
    (privacy == 'request_only' && viewer == PhotoAudience.granted);

class AudienceSelector extends StatelessWidget {
  const AudienceSelector(
      {super.key,
      required this.viewer,
      required this.onChange,
      required this.privacy});
  final PhotoAudience viewer;
  final String privacy;
  final ValueChanged<PhotoAudience> onChange;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      UiText.verbatim(l.photo_privacy_label,
          style: Theme.of(context).textTheme.labelMedium),
      Wrap(spacing: 6, children: [
        for (final entry in {
          PhotoAudience.owner: PilotText.own,
          PhotoAudience.visitor: PilotText.stranger,
          PhotoAudience.mutual: PilotText.match,
          if (privacy == 'request_only')
            PhotoAudience.granted: PilotText.approved
        }.entries)
          ChoiceChip(
              label: UiText.verbatim(entry.value(context)),
              selected: viewer == entry.key,
              onSelected: (_) => onChange(entry.key)),
      ]),
      UiText.verbatim(switch (privacy) {
        'public' => l.photo_privacy_everyone_sub,
        'mutual_only' => l.photo_privacy_mutual_sub,
        _ => l.photo_privacy_request_sub
      }),
    ]);
  }
}

const bioPrompts = [PilotText.valuePrompt, PilotText.day, PilotText.hope];
String buildBio(String lang, List<String> answers) {
  final end = switch (lang) { 'ur' => '۔', 'hi' || 'bn' => '।', _ => '.' };
  return [
    for (final (i, a) in answers.indexed)
      if (a.trim().isNotEmpty)
        '${bioPrompts[i].forLanguage(lang)} ${a.trim().replaceFirst(RegExp(r'[.।۔]+$'), '')}$end'
  ].join(' ');
}

class BioHelper extends StatefulWidget {
  const BioHelper({super.key});
  @override
  State<BioHelper> createState() => _BioHelperState();
}

class _BioHelperState extends State<BioHelper> {
  final answers = ['', '', ''];
  @override
  Widget build(BuildContext context) {
    final preview =
        buildBio(Localizations.localeOf(context).languageCode, answers);
    final ok = answers.every((a) => a.trim().isNotEmpty) &&
        preview.characters.length <= 300 &&
        !ContentFilter.hasViolation(preview);
    return AlertDialog(
      scrollable: true,
      title: UiText.verbatim(PilotText.bio(context)),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final (i, prompt) in bioPrompts.indexed)
          TextField(
              decoration: InputDecoration(labelText: prompt(context)),
              maxLength: 75,
              textInputAction:
                  i == 2 ? TextInputAction.done : TextInputAction.next,
              onChanged: (s) => setState(() => answers[i] = s)),
        if (preview.isNotEmpty)
          Semantics(liveRegion: true, child: UiText.verbatim(preview)),
        if (ContentFilter.hasViolation(preview))
          UiText.verbatim(context.uiCopy(
              'Please remove contact information from your bio. External contact details are not allowed for your safety.')),
        if (preview.characters.length > 300)
          UiText.verbatim('${preview.characters.length}/300'),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: UiText.verbatim(
                MaterialLocalizations.of(context).cancelButtonLabel)),
        FilledButton(
            onPressed: ok ? () => Navigator.pop(context, preview) : null,
            child: UiText.verbatim(
                MaterialLocalizations.of(context).okButtonLabel)),
      ],
    );
  }
}

// Deliberate allowlist. No automatic photo, full name, exact birth date,
// guardian details, income, chat, preference or contact fields.
Map<String, String> biodataFields(AppLocalizations l, OnboardingData d) {
  final entries = <String, String?>{
    l.preview_name_label: d.firstName,
    l.preview_age_label: d.age?.toString(),
    l.preview_city_label: d.cityName,
    l.preview_education_label: d.educationLabel,
    l.preview_profession_label: d.profession,
    l.about_label_bio_self: d.bio,
  };
  return {
    for (final e in entries.entries)
      if ((e.value ?? '').trim().isNotEmpty &&
          !ContentFilter.hasViolation(e.value!))
        e.key: e.value!.trim()
  };
}

class BiodataSheet extends StatefulWidget {
  const BiodataSheet({super.key, required this.data});
  final OnboardingData data;
  @override
  State<BiodataSheet> createState() => _BiodataSheetState();
}

class _BiodataSheetState extends State<BiodataSheet> {
  final selected = <String>{};
  bool busy = false;
  @override
  Widget build(BuildContext context) {
    final fields = biodataFields(AppLocalizations.of(context), widget.data);
    return Scaffold(
        appBar: AppBar(title: UiText.verbatim(PilotText.pdf(context))),
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(20), children: [
          UiText.verbatim(PilotText.private(context)),
          const SizedBox(height: 16),
          for (final e in fields.entries)
            CheckboxListTile(
                title: UiText.verbatim(e.key),
                subtitle: UiText.verbatim(e.value),
                value: selected.contains(e.key),
                onChanged: busy
                    ? null
                    : (on) => setState(() {
                          if (on == true) {
                            selected.add(e.key);
                          } else {
                            selected.remove(e.key);
                          }
                        })),
          const SizedBox(height: 16),
          FilledButton.icon(
              icon: const Icon(Icons.print_outlined),
              label: UiText.verbatim(PilotText.print(context)),
              onPressed: selected.isEmpty || busy
                  ? null
                  : () async {
                      setState(() => busy = true);
                      try {
                        await const MethodChannel(
                                'com.silarah.app/family_print')
                            .invokeMethod<void>('print', <String>[
                          PilotText.pdf(context),
                          for (final e in fields.entries)
                            if (selected.contains(e.key)) ...[e.key, e.value]
                        ]);
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: UiText.verbatim(
                                  AppLocalizations.of(context)
                                      .common_error_generic)));
                        }
                      } finally {
                        if (mounted) setState(() => busy = false);
                      }
                    }),
        ])));
  }
}
