/// A tag of a vault, as the tag view lists it (ADR-019, section 10).
final class TagSummary {
  const TagSummary({
    required this.label,
    required this.key,
    required this.noteCount,
  });

  /// The spelling of the tag's first occurrence, taking notes by path and
  /// occurrences in source order, so every device shows the same label.
  final String label;

  /// The tag's identity: [label]'s `nameKey`, shared by every spelling.
  final String key;

  /// How many notes finding this tag gives: those with the tag or a tag
  /// nested below it.
  final int noteCount;

  @override
  bool operator ==(Object other) =>
      other is TagSummary &&
      other.label == label &&
      other.key == key &&
      other.noteCount == noteCount;

  @override
  int get hashCode => Object.hash(label, key, noteCount);

  @override
  String toString() => '#$label ($noteCount)';
}
