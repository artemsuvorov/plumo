import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../../../core/directory_sync.dart';
import '../../../core/write_gate.dart';
import '../../vaults/domain/vault.dart';
import '../application/link_offer_store.dart';

/// Pending relocations as one file per vault, `<root>/<vault id>.json`,
/// written atomically. A file that cannot be read is moved aside, byte
/// for byte, to `<vault id>.unreadable.<time>.json`, never overwritten.
final class FileLinkOfferStore implements LinkOfferStore {
  FileLinkOfferStore(
    this._root, {
    DirectorySync? syncDirectory,
    DateTime Function()? now,
  }) : _sync = syncDirectory,
       _now = now ?? DateTime.now;

  final Directory _root;
  final DirectorySync? _sync;
  final DateTime Function() _now;
  final WriteGate _gate = WriteGate();

  /// Stops new writes and waits for those in flight, for a data-root move
  /// (ADR-016). A write after it throws [StoreClosedForMove]; sweeps are
  /// skipped.
  Future<void> closeForMove() => _gate.close();

  /// The pending-relocation records in [folder] that cannot be read, by
  /// file name, with why. Reads only; [load] would move a damaged record
  /// aside. Records already moved aside are not records.
  static Future<Map<String, String>> problemsIn(Directory folder) async {
    final Map<String, String> problems = <String, String>{};
    if (!await folder.exists()) {
      return problems;
    }
    await for (final FileSystemEntity entry in folder.list()) {
      final String name = p.basename(entry.path);
      if (entry is! File || !_recordName.hasMatch(name)) {
        continue;
      }
      try {
        decodePendingRelocations(await entry.readAsString());
      } on Exception catch (error) {
        problems[name] = '$error';
      }
    }
    return problems;
  }

  static final RegExp _recordName = RegExp(r'^[0-9a-f]{32}\.json$');

  File _fileOf(String vault) => File(p.join(_root.path, '$vault.json'));

  @override
  Future<LoadedRelocations> load(String vault) async {
    final File file = _fileOf(vault);
    if (!file.existsSync()) {
      return const LoadedRelocations(<PendingRelocation>[]);
    }
    try {
      return LoadedRelocations(
        decodePendingRelocations(await file.readAsString()),
      );
    } on Exception catch (error) {
      // FormatException for damaged content or encoding,
      // FileSystemException when it cannot be read.
      final String? kept = await _moveAside(vault, file);
      return LoadedRelocations(
        const <PendingRelocation>[],
        problem: kept == null
            ? 'Renames and moves from an earlier session could not be read '
                  '($error), so their links are not offered for update.'
            : 'Renames and moves from an earlier session could not be read '
                  '($error), so their links are not offered for update. The '
                  'record was kept unchanged at $kept.',
      );
    }
  }

  /// Moves an unreadable [file] aside under a name not yet taken, and
  /// returns where; null when even that failed (then it stays, and a later
  /// save replaces nothing until it is gone: see [save]).
  Future<String?> _moveAside(String vault, File file) async {
    final String stamp = _now().toUtc().toIso8601String().replaceAll(
      RegExp('[-:.]'),
      '',
    );
    for (int n = 0; n < 1000; n++) {
      final File target = File(
        p.join(
          _root.path,
          n == 0
              ? '$vault.unreadable.$stamp.json'
              : '$vault.unreadable.$stamp-$n.json',
        ),
      );
      if (target.existsSync()) {
        continue;
      }
      try {
        await file.rename(target.path);
        return target.path;
      } on FileSystemException {
        return null;
      }
    }
    return null;
  }

  @override
  Future<void> save(String vault, List<PendingRelocation> pending) =>
      _gate.run(() => _save(vault, pending));

  Future<void> _save(String vault, List<PendingRelocation> pending) async {
    final File file = _fileOf(vault);
    try {
      if (file.existsSync() && !_readable(file)) {
        // Never replace something that could not be read.
        if (await _moveAside(vault, file) == null) {
          throw const FileSystemException('an unreadable record is in the way');
        }
      }
      if (pending.isEmpty) {
        if (file.existsSync()) {
          await file.delete();
        }
        return;
      }
      await _root.create(recursive: true);
      await writeFileAtomically(
        file,
        utf8.encode(encodePendingRelocations(pending)),
      );
      await _sync?.call(_root);
    } on FileSystemException catch (error) {
      throw OfferSaveFailed(
        'The pending link updates could not be saved: '
        '${error.osError?.message ?? error.message}.',
      );
    }
  }

  static bool _readable(File file) {
    try {
      decodePendingRelocations(file.readAsStringSync());
      return true;
    } on Exception {
      return false;
    }
  }

  /// Deletes what is kept for [vault], when the vault is removed: pending
  /// relocations hold no note content, and their notes are not changed.
  void forget(VaultId vault) => _gate.runSyncIfOpen(() => _forget(vault));

  void _forget(VaultId vault) {
    if (!_root.existsSync()) {
      return;
    }
    for (final FileSystemEntity entry in _root.listSync()) {
      final String name = p.basename(entry.path);
      if (entry is File &&
          (name == '${vault.value}.json' ||
              name.startsWith('${vault.value}.unreadable.'))) {
        entry.deleteSync();
      }
    }
  }

  /// Deletes what is kept for vaults not in [known], left behind when the
  /// app stopped between removing a vault and deleting its data.
  void sweep(Set<VaultId> known) => _gate.runSyncIfOpen(() => _sweep(known));

  void _sweep(Set<VaultId> known) {
    if (!_root.existsSync()) {
      return;
    }
    final Set<String> keep = <String>{for (final VaultId id in known) id.value};
    for (final FileSystemEntity entry in _root.listSync()) {
      final String vault = p.basename(entry.path).split('.').first;
      if (entry is File && !keep.contains(vault)) {
        try {
          entry.deleteSync();
        } on FileSystemException {
          // Tried again on the next start.
        }
      }
    }
  }
}
