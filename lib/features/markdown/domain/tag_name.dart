/// Tag names (ADR-019, sections 5 and 7).
library;

import '../../vaults/domain/name_key.dart';

/// A tag as written in a note. [name] keeps the spelling exactly as
/// written; [key] is its identity, so `Work` and `work` are one tag.
final class Tag {
  Tag(this.name) : key = nameKey(name);

  final String name;
  final String key;

  @override
  bool operator ==(Object other) =>
      other is Tag && other.name == name && other.key == key;

  @override
  int get hashCode => Object.hash(name, key);

  @override
  String toString() => 'Tag($name)';
}

/// One tag character: a letter, a combining mark, a decimal digit, `_`,
/// `-`, or `/`. Matched per code point, so a letter outside the Basic
/// Multilingual Plane is one character.
final RegExp tagCharacter = RegExp(r'[\p{L}\p{M}\p{Nd}_\-/]', unicode: true);

final RegExp _tagName = RegExp(r'^[\p{L}\p{M}\p{Nd}_\-/]+$', unicode: true);
final RegExp _letter = RegExp(r'\p{L}', unicode: true);

/// Whether [name] is a valid tag name: only tag characters, at least one
/// letter, and `/` only between non-empty nesting levels.
bool isTagName(String name) =>
    _tagName.hasMatch(name) &&
    _letter.hasMatch(name) &&
    !name.startsWith('/') &&
    !name.endsWith('/') &&
    !name.contains('//');
