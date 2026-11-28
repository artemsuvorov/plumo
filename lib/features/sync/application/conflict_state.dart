/// The conflict data a vault holds, read from `.plumo/conflicts/` (ADR-018,
/// section 5): which files are copies, and which conflicts are still
/// unresolved. Derived from the vault's synchronized files only, so every
/// device that synced reads the same.
library;

import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/conflict_data.dart';

final class ConflictState {
  const ConflictState({required this.records, required this.resolved});

  static const ConflictState none = ConflictState(
    records: <ConflictRecord>[],
    resolved: <String>{},
  );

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
          resolved.add(m.group(1)!);
        }
      }
    }
  } on StorageFailure {
    return ConflictState.none;
  }
  return ConflictState(records: records, resolved: resolved);
}

/// Whether a change at [path] can change the conflict state.
bool touchesConflictData(VaultPath path) =>
    path == _folder || path.isWithin(_folder) || _folder.isWithin(path);
