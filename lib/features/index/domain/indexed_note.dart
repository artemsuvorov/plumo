import '../../links/domain/heading_anchor.dart';
import '../../links/domain/link_target_key.dart';
import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';

/// The version of everything that decides what the index holds for a note:
/// the Markdown parser, the link locator, heading rules, front-matter
/// recognition, and [nameKey]. Bump it when any of them changes; an index
/// of another version is rebuilt (ADR-012).
///
/// 4: a front-matter block is no heading or link source (ADR-019).
const int indexDerivationVersion = 4;

/// Whether [path] is a note the index holds: a Markdown file that the tree
/// shows, with no hidden (dot-named) folder or file on its way.
bool isIndexedNotePath(VaultPath path) =>
    !path.isRoot &&
    path.extension == noteExtension &&
    !path.segments.any((String segment) => segment.startsWith('.'));

/// A heading of an indexed note.
final class IndexedHeading {
  const IndexedHeading(this.level, this.text, this.key);

  final int level;
  final String text;

  /// [headingKey] of [text], for anchors.
  final String key;
}

/// A wiki link of an indexed note, as written.
final class IndexedLink {
  const IndexedLink({
    required this.target,
    required this.heading,
    required this.label,
    required this.targetKind,
    required this.targetKey,
    required this.start,
    required this.end,
    required this.context,
    required this.contextStart,
    required this.contextEnd,
  });

  final String target;
  final String? heading;
  final String? label;

  /// What [target] names, reduced to a lookup key by [linkTargetKey], for
  /// finding the links that may lead to a note.
  final LinkTargetKind targetKind;
  final String targetKey;

  /// The plain text around the link, with the link's own text at
  /// [contextStart]..[contextEnd], for showing backlinks.
  final String context;
  final int contextStart;
  final int contextEnd;

  /// The link's range in the note's text, or null when the locator and the
  /// parser disagree on this note (ADR-011, section 3).
  final int? start;
  final int? end;
}

/// A tag of an indexed note, as written (ADR-019, sections 4, 5, and 7).
final class IndexedTag {
  const IndexedTag({
    required this.name,
    required this.key,
    required this.inline,
    this.start,
    this.end,
  });

  /// The spelling as written.
  final String name;

  /// [nameKey] of [name]: the tag's identity.
  final String key;

  /// True for an inline `#tag`; false for a value of front matter's
  /// `tags`.
  final bool inline;

  /// An inline tag's range, from `#` to the end of the name, in UTF-16
  /// code units of the note's text. Null for a front-matter tag, and for
  /// every tag of a note whose tags the locator and the parser read
  /// differently.
  final int? start;
  final int? end;
}

/// What the index holds for one note. Derived from the file alone, so an
/// incremental update and a full rebuild produce the same value.
final class IndexedNote {
  const IndexedNote({
    required this.path,
    required this.size,
    required this.modified,
    required this.hash,
    required this.readable,
    required this.text,
    required this.headings,
    required this.links,
    required this.tags,
  });

  /// The note's identity, exactly as stored on disk.
  final VaultPath path;
  final int size;

  /// Modification time in milliseconds since the epoch: a hint for quick
  /// reconciliation, never proof.
  final int modified;

  /// SHA-256 of the file's bytes, in hex.
  final String hash;

  /// False when the file is not UTF-8 text. It is still a note (its title
  /// is listed and links resolve to it), with no text, headings, or links.
  final bool readable;

  /// The note's text as the editor shows it, for full-text search.
  final String text;
  final List<IndexedHeading> headings;
  final List<IndexedLink> links;

  /// Front-matter tags first, then inline tags, each in source order. An
  /// inline tag that repeats one is kept: every occurrence has a place.
  final List<IndexedTag> tags;

  String get title => noteTitleOf(path);

  /// [nameKey] of the title.
  String get titleKey => nameKey(title);

  /// The path's keys without the `.md` of the file name, as path-qualified
  /// link targets are keyed.
  String get stemKey {
    final String key = pathKeys.join('/');
    return key.endsWith(noteExtension)
        ? key.substring(0, key.length - noteExtension.length)
        : key;
  }

  /// [nameKey] of each segment of the path.
  List<String> get pathKeys => <String>[
    for (final String segment in path.segments) nameKey(segment),
  ];
}
