/// Resolving a conflict (ADR-018, sections 4, 7, and 8): the user's
/// choice, the files it leaves, and the immutable resolution event. Pure:
/// the event's bytes are fixed once made, so a re-run reuses them.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'conflict_data.dart';

/// ADR-018, section 7's choices, as written in an event.
enum ResolutionChoice { keepVersion, merged, keepBoth, keepEdit, acceptDelete }

/// One file of a resolution's outcome: its path and the hash of its bytes.
typedef FileRef = ({String path, String hash});

/// The immutable event one device writes when the user resolves.
final class ResolutionEvent {
  const ResolutionEvent({
    required this.conflictId,
    required this.choice,
    required this.kept,
    required this.removed,
    required this.resolvedAt,
  });

  final String conflictId;
  final ResolutionChoice choice;

  /// The files and versions the resolution left in place.
  final List<FileRef> kept;

  /// What it deleted or overwrote; each is an object.
  final List<FileRef> removed;

  /// The resolving device's clock, UTC: only for the 90-day list, never for
  /// identity, ordering, or deciding anything (ADR-018, section 4).
  final DateTime resolvedAt;

  static List<Object?> _refs(List<FileRef> refs) => <Object?>[
    for (final FileRef r in refs)
      <String, Object?>{'path': r.path, 'hash': r.hash},
  ];

  /// Fixed key order, no whitespace, LF, a final newline.
  Uint8List encode() => Uint8List.fromList(
    utf8.encode(
      '${jsonEncode(<String, Object?>{'format': 1, 'conflictId': conflictId, 'choice': choice.name, 'kept': _refs(kept), 'removed': _refs(removed), 'resolvedAt': resolvedAt.toUtc().toIso8601String()})}\n',
    ),
  );

  static ResolutionEvent decode(List<int> bytes) {
    final Map<String, Object?> m =
        jsonDecode(utf8.decode(bytes))! as Map<String, Object?>;
    List<FileRef> refs(String key) => <FileRef>[
      for (final Map<String, Object?> r
          in (m[key]! as List<Object?>).cast<Map<String, Object?>>())
        (path: r['path']! as String, hash: r['hash']! as String),
    ];
    return ResolutionEvent(
      conflictId: m['conflictId']! as String,
      choice: ResolutionChoice.values.byName(m['choice']! as String),
      kept: refs('kept'),
      removed: refs('removed'),
      resolvedAt: DateTime.parse(m['resolvedAt']! as String),
    );
  }
}

/// The event's path: the conflict ID and the first 16 hex of the SHA-256 of
/// its bytes, so two devices resolving add two files, never a conflict.
String resolutionPathOf(String conflictId, Uint8List eventBytes) =>
    '$conflictsFolder/resolutions/$conflictId-'
    '${contentHash(eventBytes).substring(0, 16)}.json';

/// How long "Recently resolved conflicts" lists a resolution, by this
/// device's clock (owner, 2026-11-22). Recovery data never expires.
const Duration recentlyResolved = Duration(days: 90);

/// Whether [event] belongs in the recently resolved list at [now], and
/// whether its date is uncertain (in the future by this device's clock).
({bool recent, bool uncertainDate}) recencyOf(
  ResolutionEvent event,
  DateTime now,
) {
  final bool future = event.resolvedAt.isAfter(now);
  return (
    recent: future || now.difference(event.resolvedAt) <= recentlyResolved,
    uncertainDate: future,
  );
}

/// A choice and the files it leaves: path to bytes, or null to delete.
typedef ResolutionPlan = ({
  ResolutionChoice choice,
  Map<String, Uint8List?> outcome,
});

/// The conflict's files: the placed version and the copy, if any.
Set<String> conflictFilesOf(ConflictRecord r) => <String>{
  ?r.placed.path,
  ?r.copy?.path,
};

/// Keep one version, [bytes], at [path] (the note's path, or for a rename
/// the name that version had): every other file of the conflict goes.
ResolutionPlan keepVersion(ConflictRecord r, String path, Uint8List bytes) => (
  choice: ResolutionChoice.keepVersion,
  outcome: <String, Uint8List?>{
    for (final String f in conflictFilesOf(r))
      if (f != path) f: null,
    path: bytes,
  },
);

/// The user's merged text at [path] (the note's path by default).
ResolutionPlan mergedVersion(
  ConflictRecord r,
  Uint8List bytes, {
  String? path,
}) {
  final String at = path ?? r.placed.path!;
  return (
    choice: ResolutionChoice.merged,
    outcome: <String, Uint8List?>{
      for (final String f in conflictFilesOf(r))
        if (f != at) f: null,
      at: bytes,
    },
  );
}

/// Keep both: the copy becomes an ordinary note at [path], which the user
/// named.
ResolutionPlan keepBoth(ConflictRecord r, Uint8List copyBytes, String path) {
  if (r.copy == null) {
    throw ArgumentError('delete vs. edit has no copy to keep');
  }
  return (
    choice: ResolutionChoice.keepBoth,
    outcome: <String, Uint8List?>{r.copy!.path!: null, path: copyBytes},
  );
}

/// Delete vs. edit: keep the edit, an ordinary note again.
ResolutionPlan keepEdit(ConflictRecord r) =>
    (choice: ResolutionChoice.keepEdit, outcome: const <String, Uint8List?>{});

/// Delete vs. edit: accept the deletion; the edited version stays an
/// object.
ResolutionPlan acceptDelete(ConflictRecord r) => (
  choice: ResolutionChoice.acceptDelete,
  outcome: <String, Uint8List?>{r.placed.path!: null},
);

/// How a version of a conflict is labelled (owner, 2026-11-28).
enum VersionLabel { thisDevice, otherDevice, version1, version2 }

/// The label of each version of [r], by hash. Only the device that
/// detected the conflict, and still has its detection context
/// ([localVersion]: the hash of its own version, or empty when its side was
/// the deletion), says "this device's version" and "the other device's
/// version". Every other device, and the detecting one once the context is
/// gone, says "Version 1" and "Version 2", ordered by hash. Labels are
/// never stored in synchronized files, records, or objects.
Map<String, VersionLabel> versionLabelsOf(
  ConflictRecord r, {
  String? localVersion,
}) {
  final List<String> hashes = <String>{
    for (final ConflictSide s in r.sides) ?s.hash,
  }.toList()..sort();
  if (localVersion != null &&
      (localVersion.isEmpty || hashes.contains(localVersion))) {
    return <String, VersionLabel>{
      for (final String h in hashes)
        h: h == localVersion
            ? VersionLabel.thisDevice
            : VersionLabel.otherDevice,
    };
  }
  return <String, VersionLabel>{
    for (final (int i, String h) in hashes.indexed)
      h: i == 0 ? VersionLabel.version1 : VersionLabel.version2,
  };
}

/// The words for a label.
String labelText(VersionLabel label) => switch (label) {
  VersionLabel.thisDevice => "This device's version",
  VersionLabel.otherDevice => "The other device's version",
  VersionLabel.version1 => 'Version 1',
  VersionLabel.version2 => 'Version 2',
};
