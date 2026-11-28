/// The conflict data a vault holds, read from `.plumo/conflicts/` (ADR-018,
/// section 5): which files are copies, and which conflicts are still
/// unresolved. Derived from the vault's synchronized files only, so every
/// device that synced reads the same.
library;

import 'dart:typed_data';

import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/conflict_data.dart';
import '../domain/conflict_resolution.dart';

final class ConflictState {
  const ConflictState({
    required this.records,
    required this.resolved,
    this.events = const <ResolutionEvent>[],
  });

  static const ConflictState none = ConflictState(
    records: <ConflictRecord>[],
    resolved: <String>{},
  );

  /// Every resolution event that could be read, possibly several for one
  /// conflict (two devices resolving).
  final List<ResolutionEvent> events;

  /// "Recently resolved conflicts": events from the last 90 days by
  /// [now], newest first, each with whether its date is uncertain (in the
  /// future). Every event stays under "All resolved conflicts" ([events]).
  List<({ResolutionEvent event, bool uncertainDate})> recentlyResolvedAt(
    DateTime now,
  ) {
    final List<({ResolutionEvent event, bool uncertainDate})> out =
        <({ResolutionEvent event, bool uncertainDate})>[
          for (final ResolutionEvent e in events)
            if (recencyOf(e, now) case (recent: true, :final uncertainDate))
              (event: e, uncertainDate: uncertainDate),
        ];
    out.sort((a, b) => b.event.resolvedAt.compareTo(a.event.resolvedAt));
    return out;
  }

  /// The record of [conflictId], or null.
  ConflictRecord? recordOf(String conflictId) {
    for (final ConflictRecord r in records) {
      if (r.conflictId == conflictId) {
        return r;
      }
    }
    return null;
  }

  /// Every identity record, resolved or not.
  final List<ConflictRecord> records;

  /// Conflict IDs that at least one resolution event names.
  final Set<String> resolved;

  /// Files that are copies: a file at a recorded copy path is a copy for as
  /// long as the record exists, resolved or not (ADR-018, section 5).
  Set<VaultPath> get copies => <VaultPath>{
    for (final ConflictRecord r in records)
      if (r.copy?.path case final String path) ?_pathOrNull(path),
  };

  /// The records with no resolution event yet.
  List<ConflictRecord> get unresolved => <ConflictRecord>[
    for (final ConflictRecord r in records)
      if (!resolved.contains(r.conflictId)) r,
  ];

  /// The files of unresolved conflicts, the placed version and the copy:
  /// renaming or moving them, or a folder holding them, waits for
  /// resolution (ADR-018, section 6; owner, 2026-11-22).
  Set<VaultPath> get unresolvedFiles => <VaultPath>{
    for (final ConflictRecord r in unresolved)
      ...<VaultPath?>[
        if (r.placed.path case final String placed) _pathOrNull(placed),
        if (r.copy?.path case final String copy) _pathOrNull(copy),
      ].nonNulls,
  };

  /// Why [path] may not be renamed, moved, or deleted now, or null: it is,
  /// or a folder holding, a file of an unresolved conflict.
  String? relocationBlocked(VaultPath path) {
    for (final VaultPath file in unresolvedFiles) {
      if (file == path || file.isWithin(path)) {
        return 'Resolve the conflict first.';
      }
    }
    return null;
  }

  static VaultPath? _pathOrNull(String path) {
    try {
      return VaultPath.parse(path);
    } on InvalidVaultPathException {
      return null;
    }
  }
}

final VaultPath _folder = VaultPath.parse(conflictsFolder);
final VaultPath _resolutions = VaultPath.parse('$conflictsFolder/resolutions');

/// Reads every identity record and resolution event of the vault in
/// [storage]. A record that cannot be read marks nothing; an unreadable
/// folder is treated as no conflict data, and the next read tries again.
Future<ConflictState> readConflictState(VaultStorage storage) async {
  final List<ConflictRecord> records = <ConflictRecord>[];
  final Set<String> resolved = <String>{};
  final List<ResolutionEvent> events = <ResolutionEvent>[];
  try {
    if (await storage.stat(_folder) == null) {
      return ConflictState.none;
    }
    for (final VaultEntry e in await storage.list(_folder)) {
      if (e.isDirectory || conflictIdOfRecordPath('${e.path}') == null) {
        continue;
      }
      try {
        records.add(ConflictRecord.decode(await storage.readBytes(e.path)));
      } on Object {
        continue;
      }
    }
    if (await storage.stat(_resolutions) != null) {
      for (final VaultEntry e in await storage.list(_resolutions)) {
        final RegExpMatch? m = RegExp(r'^([0-9a-f]{64})-[0-9a-f]{16}\.json$')
            .firstMatch(e.path.name);
        if (!e.isDirectory && m != null) {
          // The name alone resolves it; the content is for the lists.
          resolved.add(m.group(1)!);
          try {
            events.add(ResolutionEvent.decode(await storage.readBytes(e.path)));
          } on Object {
            continue;
          }
        }
      }
    }
  } on StorageFailure {
    return ConflictState.none;
  }
  return ConflictState(records: records, resolved: resolved, events: events);
}

/// Whether a change at [path] can change the conflict state.
bool touchesConflictData(VaultPath path) =>
    path == _folder || path.isWithin(_folder) || _folder.isWithin(path);

/// The bytes of the object [hash], checked against its name (ADR-018,
/// section 4): null when it is missing or damaged, and the caller then
/// looks for the version in sync history.
Future<Uint8List?> readConflictObject(VaultStorage storage, String hash) async {
  try {
    final Uint8List bytes = await storage.readBytes(
      VaultPath.parse(objectPathOf(hash)),
    );
    return contentHash(bytes) == hash ? bytes : null;
  } on StorageFailure {
    return null;
  }
}
