import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/name_key.dart';

/// What kind of target a wiki link names (ADR-011, section 4).
enum LinkTargetKind {
  /// A bare title, such as `[[Plan]]`.
  title,

  /// A path from the vault root, such as `[[Work/Plan]]`.
  path,

  /// No target, only a heading: the note that holds the link.
  self,

  /// A target that can never name a note (`..`, empty parts, `\`).
  invalid,
}

/// A link target reduced to what lookups compare: its kind and its key.
///
/// For a title, the key is the [nameKey] of the title without `.md`; for a
/// path, the keys of its segments joined with `/`, the last without `.md`.
/// The index stores this for every link, so the notes a link may name can
/// be found by key; which one it names is decided by the full lookup
/// rules, as `NoteLinkResolver` applies them.
({LinkTargetKind kind, String key}) linkTargetKey(String target) {
  final String t = target.trim();
  if (t.isEmpty) {
    return (kind: LinkTargetKind.self, key: '');
  }
  if (t.contains(r'\')) {
    return (kind: LinkTargetKind.invalid, key: '');
  }
  if (!t.contains('/')) {
    return (kind: LinkTargetKind.title, key: nameKey(_stem(t)));
  }
  final List<String> segments = (t.startsWith('/') ? t.substring(1) : t)
      .split('/')
      .map((String s) => s.trim())
      .toList();
  final String stem = _stem(segments.last).trim();
  if (stem.isEmpty ||
      segments.any((String s) => s.isEmpty || s == '.' || s == '..')) {
    return (kind: LinkTargetKind.invalid, key: '');
  }
  return (
    kind: LinkTargetKind.path,
    key: <String>[
      for (final String s in segments.take(segments.length - 1)) nameKey(s),
      nameKey(stem),
    ].join('/'),
  );
}

String _stem(String name) => nameKey(name).endsWith(noteExtension)
    ? name.substring(0, name.length - noteExtension.length)
    : name;
