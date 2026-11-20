/// The parts of a link update that do not touch files or the clock
/// (ADR-013): the edits to one note, the journal that records an update,
/// and the state of a note judged from its bytes.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../notes/domain/note_text_format.dart';
import '../../vaults/domain/vault_path.dart';

/// The SHA-256 of [bytes], in hex.
String hashOf(List<int> bytes) => sha256.convert(bytes).toString();

/// One link target to replace: [start] to [end] (UTF-16 offsets into the
/// note's decoded text, see `decodeNote`) holds [oldTarget] and becomes
/// [newTarget].
final class TargetEdit {
  const TargetEdit({
    required this.start,
    required this.end,
    required this.oldTarget,
    required this.newTarget,
  });

  final int start;
  final int end;
  final String oldTarget;
  final String newTarget;

  @override
  bool operator ==(Object other) =>
      other is TargetEdit &&
      other.start == start &&
      other.end == end &&
      other.oldTarget == oldTarget &&
      other.newTarget == newTarget;

  @override
  int get hashCode => Object.hash(start, end, oldTarget, newTarget);

  @override
  String toString() => 'TargetEdit($start-$end "$oldTarget" -> "$newTarget")';
}

/// Why [target] cannot be written as a link target, or null when it can.
///
/// A new target must not change what the link is: no brackets, label or
/// heading separators, escapes, or line breaks, and no surrounding space,
/// which the parser would trim (ADR-011, section 2).
String? linkTargetProblem(String target) {
  if (target.isEmpty) {
    return 'is empty';
  }
  if (target.trim() != target) {
    return 'starts or ends with a space';
  }
  for (final String c in const <String>['[', ']', '|', '#', r'\', '\r', '\n']) {
    if (target.contains(c)) {
      return 'contains "${c == '\r' || c == '\n' ? 'a line break' : c}"';
    }
  }
  return null;
}

/// [text] with every edit applied. Throws [ArgumentError] when the edits
/// overlap, fall outside the text, do not find their old target where they
/// say, or would write a target that is not allowed.
String applyTargetEdits(String text, List<TargetEdit> edits) {
  final List<TargetEdit> sorted = <TargetEdit>[...edits]
    ..sort((TargetEdit a, TargetEdit b) => a.start.compareTo(b.start));
  final StringBuffer out = StringBuffer();
  int at = 0;
  for (final TargetEdit edit in sorted) {
    if (edit.start < at || edit.end < edit.start || edit.end > text.length) {
      throw ArgumentError.value(edit, 'edits', 'overlapping or out of range');
    }
    if (text.substring(edit.start, edit.end) != edit.oldTarget) {
      throw ArgumentError.value(edit, 'edits', 'old target not found there');
    }
    final String? problem = linkTargetProblem(edit.newTarget);
    if (problem != null) {
      throw ArgumentError.value(edit, 'edits', 'new target $problem');
    }
    out
      ..write(text.substring(at, edit.start))
      ..write(edit.newTarget);
    at = edit.end;
  }
  out.write(text.substring(at));
  return out.toString();
}

/// The bytes of a note file after [edits]: [original] decoded as the
/// editor would, edited, and encoded in its own format, so every byte
/// outside the edited targets stays the same. Throws [FormatException]
/// for bytes that are not UTF-8 and [ArgumentError] for bad edits.
Uint8List updatedBytesOf(Uint8List original, List<TargetEdit> edits) {
  final DecodedNote decoded = decodeNote(original);
  return encodeNote(applyTargetEdits(decoded.text, edits), decoded.format);
}

/// What a link update is doing, as last recorded. Advisory only: what is
/// done to a note is decided by its bytes ([NoteState]).
enum JournalStatus {
  /// Notes are being updated; found at open, the update was interrupted.
  applying,

  /// Every note was dealt with; the update can still be undone.
  applied,

  /// Notes are being restored; found at open, the undo was interrupted.
  undoing,

  /// Every note was dealt with by an undo.
  undone;

  bool get interrupted => this == applying || this == undoing;
}

/// The state of one note of an update, judged from its current bytes
/// (ADR-013, section 4).
enum NoteState {
  /// The file holds exactly the original content.
  original,

  /// The file holds exactly the updated content.
  updated,

  /// The file is gone.
  missing,

  /// The file holds something else: changed by another program, sync, or
  /// an edit. Never overwritten.
  changedElsewhere,
}

/// What happened to one note the last time an update or undo ran.
enum NoteOutcome {
  /// The updated content was written.
  updated,

  /// It already had the updated content.
  alreadyUpdated,

  /// The original content was written back.
  restored,

  /// It already had the original content.
  alreadyOriginal,

  /// Left alone: its content is neither the original nor the update.
  changedElsewhere,

  /// Left alone: the file is gone.
  missing,

  /// Writing it failed; [JournalEntry.detail] says why.
  writeFailed,

  /// Left alone: the journal's record of it does not add up.
  damaged;

  /// Whether the note ended where the action wanted it.
  bool get succeeded =>
      this == updated ||
      this == alreadyUpdated ||
      this == restored ||
      this == alreadyOriginal;
}

/// One note of a link update.
final class JournalEntry {
  JournalEntry({
    required this.path,
    required this.original,
    required this.edits,
    required this.updatedHash,
    String? originalHash,
    this.outcome,
    this.detail,
  }) : originalHash = originalHash ?? hashOf(original);

  final VaultPath path;

  /// The exact bytes the file had before the update.
  final Uint8List original;
  final String originalHash;
  final List<TargetEdit> edits;
  final String updatedHash;

  /// What the last run did to this note; null before any run.
  final NoteOutcome? outcome;
  final String? detail;

  /// The updated bytes, derived again from [original] and [edits]. Null
  /// when they do not hash to [updatedHash], so a damaged record is never
  /// written to a note.
  Uint8List? get updated {
    try {
      final Uint8List bytes = updatedBytesOf(original, edits);
      return hashOf(bytes) == updatedHash ? bytes : null;
    } on Object {
      return null;
    }
  }

  /// The note's state when the file holds [current] (null: missing).
  NoteState stateOf(Uint8List? current) {
    if (current == null) {
      return NoteState.missing;
    }
    final String hash = hashOf(current);
    if (hash == originalHash) {
      return NoteState.original;
    }
    if (hash == updatedHash) {
      return NoteState.updated;
    }
    return NoteState.changedElsewhere;
  }

  JournalEntry withOutcome(NoteOutcome outcome, [String? detail]) =>
      JournalEntry(
        path: path,
        original: original,
        originalHash: originalHash,
        edits: edits,
        updatedHash: updatedHash,
        outcome: outcome,
        detail: detail,
      );
}

/// A note the update leaves out, and why. Recorded so the report can say.
final class ExcludedNote {
  const ExcludedNote(this.path, this.reason);

  final VaultPath path;

  /// Can be shown as it is.
  final String reason;
}

/// The durable record of one link update (ADR-013, section 3).
final class LinkUpdateJournal {
  LinkUpdateJournal({
    required this.id,
    required this.vault,
    required this.created,
    required this.description,
    required this.status,
    required List<JournalEntry> entries,
    List<ExcludedNote> excluded = const <ExcludedNote>[],
  }) : entries = List<JournalEntry>.unmodifiable(entries),
       excluded = List<ExcludedNote>.unmodifiable(excluded);

  /// The current version of the stored form.
  static const int format = 1;

  /// Unique among the vault's updates; sorts by creation.
  final String id;

  /// The id of the vault, as the registry stores it.
  final String vault;
  final DateTime created;

  /// Such as "Rename Plan to Roadmap".
  final String description;
  final JournalStatus status;
  final List<JournalEntry> entries;
  final List<ExcludedNote> excluded;

  LinkUpdateJournal copyWith({
    JournalStatus? status,
    List<JournalEntry>? entries,
  }) => LinkUpdateJournal(
    id: id,
    vault: vault,
    created: created,
    description: description,
    status: status ?? this.status,
    entries: entries ?? this.entries,
    excluded: excluded,
  );

  /// The stored form: the body as a JSON string, with its checksum, so a
  /// truncated or damaged file is recognized.
  String encode() {
    final String body = jsonEncode(<String, Object?>{
      'id': id,
      'vault': vault,
      'created': created.toUtc().toIso8601String(),
      'description': description,
      'status': status.name,
      'entries': <Object?>[
        for (final JournalEntry e in entries)
          <String, Object?>{
            'path': e.path.toString(),
            'original': base64Encode(e.original),
            'originalHash': e.originalHash,
            'updatedHash': e.updatedHash,
            'edits': <Object?>[
              for (final TargetEdit edit in e.edits)
                <String, Object?>{
                  'start': edit.start,
                  'end': edit.end,
                  'old': edit.oldTarget,
                  'new': edit.newTarget,
                },
            ],
            'outcome': e.outcome?.name,
            'detail': e.detail,
          },
      ],
      'excluded': <Object?>[
        for (final ExcludedNote x in excluded)
          <String, Object?>{'path': x.path.toString(), 'reason': x.reason},
      ],
    });
    return jsonEncode(<String, Object?>{
      'format': format,
      'checksum': hashOf(utf8.encode(body)),
      'body': body,
    });
  }

  /// Reads the stored form. Throws [JournalUnreadable] for anything that
  /// is not a complete, intact journal of a known format, so nothing is
  /// ever done on the strength of a damaged one.
  static LinkUpdateJournal decode(String stored) {
    try {
      final Map<String, Object?> outer =
          jsonDecode(stored) as Map<String, Object?>;
      if (outer['format'] != format) {
        throw JournalUnreadable('unknown format ${outer['format']}');
      }
      final String body = outer['body']! as String;
      if (hashOf(utf8.encode(body)) != outer['checksum']) {
        throw const JournalUnreadable('its checksum does not match');
      }
      final Map<String, Object?> j = jsonDecode(body) as Map<String, Object?>;
      final List<JournalEntry> entries = <JournalEntry>[
        for (final Object? raw in j['entries']! as List<Object?>)
          _entry(raw! as Map<String, Object?>),
      ];
      return LinkUpdateJournal(
        id: j['id']! as String,
        vault: j['vault']! as String,
        created: DateTime.parse(j['created']! as String),
        description: j['description']! as String,
        status: JournalStatus.values.byName(j['status']! as String),
        entries: entries,
        excluded: <ExcludedNote>[
          for (final Object? raw in j['excluded']! as List<Object?>)
            _excluded(raw! as Map<String, Object?>),
        ],
      );
    } on JournalUnreadable {
      rethrow;
    } on Object catch (error) {
      // Wrong types, missing fields, bad base64 or paths, bad JSON.
      throw JournalUnreadable('it is incomplete or damaged ($error)');
    }
  }

  static ExcludedNote _excluded(Map<String, Object?> x) => ExcludedNote(
    VaultPath.parse(x['path']! as String),
    x['reason']! as String,
  );

  static TargetEdit _edit(Map<String, Object?> e) => TargetEdit(
    start: e['start']! as int,
    end: e['end']! as int,
    oldTarget: e['old']! as String,
    newTarget: e['new']! as String,
  );

  static JournalEntry _entry(Map<String, Object?> e) {
    final Uint8List original = base64Decode(e['original']! as String);
    final String originalHash = e['originalHash']! as String;
    if (hashOf(original) != originalHash) {
      throw const JournalUnreadable('an original does not match its hash');
    }
    final String? outcome = e['outcome'] as String?;
    return JournalEntry(
      path: VaultPath.parse(e['path']! as String),
      original: original,
      originalHash: originalHash,
      updatedHash: e['updatedHash']! as String,
      edits: <TargetEdit>[
        for (final Object? raw in e['edits']! as List<Object?>)
          _edit(raw! as Map<String, Object?>),
      ],
      outcome: outcome == null ? null : NoteOutcome.values.byName(outcome),
      detail: e['detail'] as String?,
    );
  }
}

/// A stored journal that cannot be used. [reason] can be shown.
final class JournalUnreadable implements Exception {
  const JournalUnreadable(this.reason);

  final String reason;

  @override
  String toString() => 'JournalUnreadable: $reason';
}
