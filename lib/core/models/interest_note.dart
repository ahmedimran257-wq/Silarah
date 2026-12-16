import '../../l10n/generated/app_localizations.dart';

/// Stable English wire values keep existing clients readable. Localize at
/// display time, even after a language change. Never accept a translated draft.
enum InterestNote {
  greeting('Assalamu alaikum. I liked your profile.'),
  valuesInCommon('It seems we share similar values.'),
  future('Would you like to talk about our plans for the future?'),
  families('Could our families speak when you feel ready?');

  const InterestNote(this.wire);
  final String wire;

  static InterestNote? fromWire(String? value) {
    for (final option in values) {
      if (option.wire == value) return option;
    }
    return null;
  }

  String label(AppLocalizations l10n) => switch (this) {
        greeting => l10n.interestNoteGreeting,
        valuesInCommon => l10n.interestNoteValues,
        future => l10n.interestNoteFuture,
        families => l10n.interestNoteFamilies,
      };
}
