import 'dart:typed_data';

import '../../markdown/data/markdown_package_parser.dart';
import '../../markdown/domain/markdown_document.dart';
import '../../markdown/domain/wiki_link.dart';
import '../../markdown/domain/wiki_link_locator.dart';
import '../../notes/domain/note_text_format.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/link_update.dart';

/// The new target for [link] in [note], or null to leave the link as it
/// is. Supplied by whoever asks for the update (a rename, in slice 8).
typedef NewTargetOf = String? Function(VaultPath note, LocatedWikiLink link);

/// One link as the preview shows it: the whole link before and after.
final class LinkChange {
  const LinkChange({
    required this.line,
    required this.before,
    required this.after,
  });

  /// 1-based line of the note the link is on.
  final int line;
  final String before;
  final String after;

  @override
  String toString() => '$line: $before -> $after';
}

/// One note the update would change, with the record the journal keeps.
final class PlannedNote {
  const PlannedNote(this.entry, this.changes);

  final JournalEntry entry;
  final List<LinkChange> changes;

  VaultPath get path => entry.path;
}

/// What a link update would do, for the preview (ADR-013, section 2).
/// Nothing has been written when a plan exists.
final class LinkUpdatePlan {
  LinkUpdatePlan({
    required this.description,
    required List<PlannedNote> notes,
    required List<ExcludedNote> excluded,
  }) : notes = List<PlannedNote>.unmodifiable(
         <PlannedNote>[...notes]..sort(
           (PlannedNote a, PlannedNote b) =>
               a.path.toString().compareTo(b.path.toString()),
         ),
       ),
       excluded = List<ExcludedNote>.unmodifiable(excluded);

  final String description;

  /// In path order, which is also the order they are written in.
  final List<PlannedNote> notes;
  final List<ExcludedNote> excluded;

  int get linkCount =>
      notes.fold(0, (int sum, PlannedNote note) => sum + note.changes.length);

  bool get isEmpty => notes.isEmpty;
}

/// Plans the update of one note whose file holds [bytes]. Returns null
/// when no link of it changes, a [PlannedNote] when some do, and an
/// [ExcludedNote] when the note must not be written.
///
/// Only target ranges are replaced. The result is checked by reading the
/// new text again: it must have the same links, with the same headings
/// and labels, and the expected targets; anything else excludes the note.
Object? planNote(VaultPath path, Uint8List bytes, NewTargetOf newTargetOf) {
  final DecodedNote decoded;
  try {
    decoded = decodeNote(bytes);
  } on FormatException {
    return ExcludedNote(path, 'It is not UTF-8 text.');
  }
  final String text = decoded.text;
  final MarkdownDocument document = parseMarkdown(text);
  final ({List<LocatedWikiLink> links, bool agrees}) located =
      locateWikiLinksChecked(text, document);
  final List<TargetEdit> edits = <TargetEdit>[];
  final List<String?> expected = <String?>[];
  for (final LocatedWikiLink link in located.links) {
    final WikiLinkParts parts = link.parts;
    final String? wanted = parts.target.isEmpty
        ? null
        : newTargetOf(path, link);
    if (wanted == null || wanted == parts.target) {
      expected.add(parts.target);
      continue;
    }
    edits.add(
      TargetEdit(
        start: parts.targetStart,
        end: parts.targetEnd,
        oldTarget: parts.target,
        newTarget: wanted,
      ),
    );
    expected.add(wanted);
  }
  if (edits.isEmpty) {
    return located.agrees
        ? null
        : ExcludedNote(path, 'Its links could not be located exactly.');
  }
  if (!located.agrees) {
    return ExcludedNote(path, 'Its links could not be located exactly.');
  }
  final String newText;
  try {
    newText = applyTargetEdits(text, edits);
  } on ArgumentError catch (error) {
    return ExcludedNote(
      path,
      'A new link target is not allowed (${error.message}).',
    );
  }
  if (!_onlyTargetsChanged(located.links, newText, expected)) {
    return ExcludedNote(
      path,
      'Updating it would change more than the link targets.',
    );
  }
  final Uint8List updated = encodeNote(newText, decoded.format);
  final List<LinkChange> changes = <LinkChange>[
    for (final TargetEdit edit in edits) _changeOf(text, located.links, edit),
  ];
  return PlannedNote(
    JournalEntry(
      path: path,
      original: bytes,
      edits: edits,
      updatedHash: hashOf(updated),
    ),
    changes,
  );
}

/// Whether [newText] has exactly the links [before] had, with the same
/// headings and labels, and the targets [expected], in order.
bool _onlyTargetsChanged(
  List<LocatedWikiLink> before,
  String newText,
  List<String?> expected,
) {
  final ({List<LocatedWikiLink> links, bool agrees}) after =
      locateWikiLinksChecked(newText, parseMarkdown(newText));
  if (!after.agrees || after.links.length != before.length) {
    return false;
  }
  for (int i = 0; i < before.length; i++) {
    final WikiLinkParts a = before[i].parts;
    final WikiLinkParts b = after.links[i].parts;
    if (b.target != expected[i] ||
        b.heading != a.heading ||
        b.label != a.label) {
      return false;
    }
  }
  return true;
}

LinkChange _changeOf(
  String text,
  List<LocatedWikiLink> links,
  TargetEdit edit,
) {
  final LocatedWikiLink link = links.firstWhere(
    (LocatedWikiLink l) => l.parts.targetStart == edit.start,
  );
  final String before = text.substring(link.start, link.end);
  final int from = edit.start - link.start;
  final int to = edit.end - link.start;
  final String after =
      before.substring(0, from) + edit.newTarget + before.substring(to);
  int line = 1;
  for (int i = 0; i < link.start; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      line++;
    }
  }
  return LinkChange(line: line, before: before, after: after);
}

/// Plans each of [notes] as [planNote] does: a [PlannedNote], an
/// [ExcludedNote], or null, in order. The app runs this away from the UI
/// isolate (see `VaultScanner`); everything it is given and returns can
/// cross isolates.
typedef NotePlanner = Future<List<Object?>> Function(
  List<VaultPath> notes,
  NewTargetOf newTargetOf,
);

/// Reads [note] from [storage] and plans it, as [planNote] does; a note
/// that cannot be read is excluded with the reason.
Future<Object?> planNoteIn(
  VaultStorage storage,
  VaultPath note,
  NewTargetOf newTargetOf,
) async {
  final Uint8List bytes;
  try {
    bytes = await storage.readBytes(note);
  } on EntryNotFound {
    return ExcludedNote(note, 'It no longer exists.');
  } on StorageFailure catch (failure) {
    return ExcludedNote(note, failure.message);
  }
  return planNote(note, bytes, newTargetOf);
}
