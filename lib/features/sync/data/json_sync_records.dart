/// Each binding's sync record in the sync area (doc 18, "The record"):
/// `<sync>/<bindingId>.record/record.json`, the bytes of every version it
/// names under `versions/<sha256>`, and `last-report.json`. Every file is
/// written atomically; a version is written and flushed before the record
/// that names it.
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../../../core/write_gate.dart';
import '../domain/sync_record.dart';

final class JsonSyncRecords implements SyncRecordStore {
  JsonSyncRecords(this.folder);

  /// The sync area's folder.
  final Directory folder;
  final WriteGate _gate = WriteGate();

  Directory _dirOf(String bindingId) =>
      Directory(p.join(folder.path, '$bindingId.record'));

  File _recordOf(String bindingId) =>
      File(p.join(_dirOf(bindingId).path, 'record.json'));

  /// Stops new writes, for a data-root move.
  Future<void> closeForMove() => _gate.close();

  @override
  Future<RecordRead> load(String bindingId) async {
    final File f = _recordOf(bindingId);
    if (!await f.exists()) {
      return const NoRecord();
    }
    final SyncRecord record;
    try {
      record = SyncRecord.decode(await f.readAsBytes());
    } on Object catch (error) {
      return RecordUnreadable('the record cannot be read: $error');
    }
    if (record.bindingId != bindingId) {
      return const RecordUnreadable('the record names another binding');
    }
    // Every version it names must be there with matching bytes.
    for (final TouchedPath t in record.touched) {
      for (final String? hash in <String?>[t.original, t.planned]) {
        if (hash == null) {
          continue;
        }
        try {
          await version(bindingId, hash);
        } on Object catch (error) {
          return RecordUnreadable('${t.path}: $error');
        }
      }
    }
    return RecordFound(record);
  }

  @override
  Future<void> save(
    SyncRecord record, {
    Map<String, List<int>> versions = const <String, List<int>>{},
  }) => _gate.run(() async {
    final Directory dir = _dirOf(record.bindingId);
    final Directory vdir = Directory(p.join(dir.path, 'versions'));
    await vdir.create(recursive: true);
    for (final MapEntry<String, List<int>> v in versions.entries) {
      if (sha256.convert(v.value).toString() != v.key) {
        throw ArgumentError('version ${v.key} does not match its bytes');
      }
      final File f = File(p.join(vdir.path, v.key));
      if (!await f.exists()) {
        await writeFileAtomically(f, v.value);
      }
    }
    await writeFileAtomically(_recordOf(record.bindingId), record.encode());
  });

  @override
  Future<List<int>> version(String bindingId, String hash) async {
    final File f = File(p.join(_dirOf(bindingId).path, 'versions', hash));
    final List<int> bytes = await f.readAsBytes();
    if (sha256.convert(bytes).toString() != hash) {
      throw FormatException('version $hash does not match its bytes');
    }
    return bytes;
  }

  @override
  Future<void> saveReport(String bindingId, SyncReport report) =>
      _gate.run(() async {
        final Directory dir = _dirOf(bindingId);
        await dir.create(recursive: true);
        await writeFileAtomically(
          File(p.join(dir.path, 'last-report.json')),
          report.encode(),
        );
      });

  @override
  Future<SyncReport?> lastReport(String bindingId) async {
    final File f = File(p.join(_dirOf(bindingId).path, 'last-report.json'));
    if (!await f.exists()) {
      return null;
    }
    return SyncReport.decode(await f.readAsBytes());
  }

  @override
  Future<void> saveTimes(String bindingId, SyncTimes times) =>
      _gate.run(() async {
        final Directory dir = _dirOf(bindingId);
        await dir.create(recursive: true);
        await writeFileAtomically(
          File(p.join(dir.path, 'times.json')),
          times.encode(),
        );
      });

  @override
  Future<SyncTimes> times(String bindingId) async {
    final File f = File(p.join(_dirOf(bindingId).path, 'times.json'));
    if (!await f.exists()) {
      return SyncTimes.none;
    }
    return SyncTimes.decode(await f.readAsBytes());
  }

  /// The record first, then its versions, so that a crash in between
  /// leaves versions no record names, never a record without versions.
  @override
  Future<void> delete(String bindingId) => _gate.run(() async {
    final File record = _recordOf(bindingId);
    if (await record.exists()) {
      await record.delete();
    }
    final Directory vdir = Directory(
      p.join(_dirOf(bindingId).path, 'versions'),
    );
    if (await vdir.exists()) {
      await vdir.delete(recursive: true);
    }
  });
}
