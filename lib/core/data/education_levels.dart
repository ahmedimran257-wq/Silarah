/// Shared, ordered thresholds for profile writes and minimum-education searches.
/// These are persisted values. Translate only at the point of display.
const educationLevels = [
  'Below Secondary',
  'Secondary / O-Level',
  'Higher Secondary / A-Level',
  'Diploma / Associate',
  "Bachelor's Degree",
  "Master's Degree",
  'Doctorate / PhD',
];

String? educationLabelForRank(int rank) =>
    rank > 0 && rank <= educationLevels.length
        ? educationLevels[rank - 1]
        : null;

String? canonicalEducationLabel(String? selected) => switch (selected) {
      'Matric' => educationLevels[1],
      'Intermediate' => educationLevels[2],
      "Bachelor's" => educationLevels[4],
      "Master's" => educationLevels[5],
      'PhD' => educationLevels[6],
      _ => selected,
    };

int? educationRankFor(String? selected) {
  final label = canonicalEducationLabel(selected);
  // Preserve existing saved thresholds for legacy categories with no direct equivalent.
  if (label == 'Professional Degree') return 6;
  if (label == 'Other') return 7;
  if (label == null) return null;
  final index = educationLevels.indexOf(label);
  return index < 0 ? null : index + 1;
}
