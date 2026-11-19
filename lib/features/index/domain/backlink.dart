import '../../vaults/domain/vault_path.dart';

/// A link in [source] that leads to a note (ADR-011, section 7).
final class Backlink {
  const Backlink({
    required this.source,
    required this.position,
    required this.heading,
    required this.label,
    required this.start,
    required this.end,
    required this.context,
    required this.contextStart,
    required this.contextEnd,
    required this.alsoMeans,
  });

  /// The note that holds the link.
  final VaultPath source;

  /// The link's number among the links of [source], from 0.
  final int position;

  /// The heading anchor and label as written.
  final String? heading;
  final String? label;

  /// The link's range in the source note's text, or null when it is not
  /// known for sure (ADR-011, section 3).
  final int? start;
  final int? end;

  /// The plain text around the link, with the link's own text at
  /// [contextStart]..[contextEnd].
  final String context;
  final int contextStart;
  final int contextEnd;

  /// The other notes this link may mean. Empty when it leads to this note
  /// alone; otherwise the link is ambiguous and is listed under each of
  /// its notes, marked so.
  final List<VaultPath> alsoMeans;

  bool get ambiguous => alsoMeans.isNotEmpty;

  @override
  String toString() =>
      '$source#$position${ambiguous ? ' (ambiguous: $alsoMeans)' : ''}';
}
