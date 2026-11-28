/// Removing what a move leaves behind (ADR-016, section 7): a copy that
/// will not be used, a lease, a retired root. Every deletion here needs
/// proof that the move made what it deletes, and none follows a link.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../../../core/directory_sync.dart';
import '../data/data_root_files.dart';
import '../data/data_root_locks.dart';
import '../domain/data_root_records.dart';

/// What discarding a copy gave.
sealed class DiscardOutcome {
  const DiscardOutcome();
}

/// The destination holds nothing of the copy but at most its lock file,
/// and neither root holds this move's lease.
final class Discarded extends DiscardOutcome {
  const Discarded({this.destinationKept = false});

  /// The destination's content could not be proven to be the copy, or
  /// the destination was not there, so it was left as it is.
  final bool destinationKept;

  @override
  String toString() => 'Discarded(destinationKept: $destinationKept)';
}

/// Nothing was deleted: the destination's content cannot be proven to be
/// this move's copy.
final class DiscardRefused extends DiscardOutcome {
  const DiscardRefused(this.reason);

  final String reason;

  @override
  String toString() => 'DiscardRefused($reason)';
}

/// Some of the copy could not be deleted; the leases stay. Try again
/// later.
final class DiscardIncomplete extends DiscardOutcome {
  const DiscardIncomplete(this.leftovers);

  final List<String> leftovers;

  @override
  String toString() => 'DiscardIncomplete($leftovers)';
}

/// Discards what a copy of [move] left in its destination: everything
/// but the lock file, but only if the destination's lease names [move];
/// then that lease, then the source's if it names [move]. A destination
/// without a lease is accepted only if it holds nothing but its lock
/// file. The source's content is never touched.
///
/// Holding [source]'s lock, and [destination]'s unless the destination
/// is not there at all, which leaves nothing to discard. With [keepUnproven]
/// a destination whose content cannot be proven to be the copy is left
/// alone and the leases are still removed, as a rollback to an untouched
/// source does; without it, nothing is done.
Future<DiscardOutcome> discardCopy(
  RootMove move, {
  required RootLock source,
  RootLock? destination,
  bool keepUnproven = false,
  DirectorySync? syncDirectory,
}) async {
  if (!source.isHeld || !p.equals(source.root, move.source.path)) {
    return const DiscardRefused('the source lock is not held');
  }
  bool kept = false;
  if (destination == null) {
    if (await FileSystemEntity.type(move.destination.path) !=
        FileSystemEntityType.notFound) {
      return const DiscardRefused('the destination lock is not held');
    }
    if (!keepUnproven) {
      return const DiscardRefused('the destination is not there');
    }
    kept = true;
  } else {
    if (!destination.isHeld ||
        !p.equals(destination.root, move.destination.path)) {
      return const DiscardRefused('the destination lock is not held');
    }
    final String root = move.destination.path;
    // A lease write killed before its rename: the move's own temporary
    // file, written before anything else of the copy.
    await removeRecordTemps(root, DataRootFileNames.lease);
    final RecordRead<MigrationLease> lease = await readRecord(
      File(p.join(root, DataRootFileNames.lease)),
      MigrationLease.fromJson,
    );
    switch (lease) {
      case RecordFound<MigrationLease>(:final MigrationLease record)
          when record.moveId == move.id && record.role == LeaseRole.destination:
        final List<String> left = await emptyFolder(
          root,
          keep: <String>{DataRootFileNames.rootLock, DataRootFileNames.lease},
        );
        if (left.isNotEmpty) {
          return DiscardIncomplete(left);
        }
        if (!await deleteRootFile(
          root,
          DataRootFileNames.lease,
          syncDirectory: syncDirectory,
        )) {
          return const DiscardIncomplete(<String>[DataRootFileNames.lease]);
        }
      case RecordMissing<MigrationLease>()
          when await contentBesideLock(root) == null:
        break;
      default:
        if (!keepUnproven) {
          return DiscardRefused('the destination lease is $lease');
        }
        kept = true;
    }
  }
  if (!await removeMoveLease(
    move.source.path,
    move.id,
    syncDirectory: syncDirectory,
  )) {
    return const DiscardIncomplete(<String>['the source lease']);
  }
  return Discarded(destinationKept: kept);
}

/// Removes [root]'s lease if it names [move]. True if no lease naming
/// [move] is left there; a lease of another move, or one that cannot be
/// read, is left alone.
Future<bool> removeMoveLease(
  String root,
  MoveId move, {
  DirectorySync? syncDirectory,
}) async {
  // A lease write the process was killed in the middle of leaves its
  // temporary file; only a move writes one, so it goes with the lease.
  await removeRecordTemps(root, DataRootFileNames.lease);
  final RecordRead<MigrationLease> lease = await readRecord(
    File(p.join(root, DataRootFileNames.lease)),
    MigrationLease.fromJson,
  );
  if (lease is! RecordFound<MigrationLease> || lease.record.moveId != move) {
    return true;
  }
  return deleteRootFile(
    root,
    DataRootFileNames.lease,
    syncDirectory: syncDirectory,
  );
}

/// Deletes the temporary files an atomic write of the record [name] in
/// [folder] left when its process was killed before the rename
/// (`<name>.<token>.plumo-tmp`). True if none is left. Only the writer of
/// that record makes them, so nothing else is touched.
Future<bool> removeRecordTemps(String folder, String name) async {
  final RegExp temp = RegExp(
    '^${RegExp.escape(name)}'
    r'\.[0-9a-f]+'
    '${RegExp.escape(atomicWriteTempSuffix)}'
    r'$',
  );
  bool all = true;
  try {
    await for (final FileSystemEntity entry in Directory(
      folder,
    ).list(followLinks: false)) {
      if (entry is File && temp.hasMatch(p.basename(entry.path))) {
        try {
          await entry.delete();
        } on FileSystemException {
          all = false;
        }
      }
    }
  } on FileSystemException {
    return false;
  }
  return all;
}

/// Deletes the file [name] in [root]; true if it is gone.
Future<bool> deleteRootFile(
  String root,
  String name, {
  DirectorySync? syncDirectory,
}) async {
  final File file = File(p.join(root, name));
  try {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      await file.delete();
    }
    await syncDirectory?.call(Directory(root));
    return true;
  } on FileSystemException {
    return false;
  }
}

/// Deletes everything in [root] but the names in [keep] at its top,
/// without following links: a link is removed as a link. Returns what
/// could not be deleted.
Future<List<String>> emptyFolder(
  String root, {
  required Set<String> keep,
}) async {
  final List<String> left = <String>[];
  Future<void> clear(Directory folder, String relative) async {
    final List<FileSystemEntity> entries;
    try {
      entries = await folder.list(followLinks: false).toList();
    } on FileSystemException {
      left.add(relative.isEmpty ? '.' : relative);
      return;
    }
    for (final FileSystemEntity entry in entries) {
      final String name = p.basename(entry.path);
      final String path = relative.isEmpty ? name : '$relative/$name';
      if (relative.isEmpty && keep.contains(name)) {
        continue;
      }
      try {
        switch (entry) {
          case Link():
            await entry.delete();
          case Directory():
            await clear(entry, path);
            await entry.delete();
          default:
            await entry.delete();
        }
      } on FileSystemException {
        left.add(path);
      }
    }
  }

  await clear(Directory(root), '');
  return left;
}

/// Null if [root] holds nothing but its lock file; otherwise names what
/// is there.
Future<String?> contentBesideLock(String root) async {
  final List<FileSystemEntity> entries;
  try {
    entries = await Directory(root).list(followLinks: false).toList();
  } on FileSystemException catch (error) {
    return error.message;
  }
  for (final FileSystemEntity entry in entries) {
    if (p.basename(entry.path) != DataRootFileNames.rootLock) {
      return p.basename(entry.path);
    }
  }
  return null;
}
