/// Reading and writing the data-root records as files (ADR-016).
///
/// A read never repairs, replaces, or deletes anything: a missing,
/// unreadable, or newer file is reported as such, so startup can show a
/// recovery state instead of starting over. A write is atomic (a flushed
/// temporary file renamed over the target) and never creates folders,
/// because folders are created only after the checks that decide them.
library;

import 'dart:convert';
import 'dart:io';

import '../../../core/atomic_file.dart';
import '../../../core/directory_sync.dart';
import '../domain/data_root_records.dart';

/// What reading a record file found.
sealed class RecordRead<T> {
  const RecordRead();
}

/// There is no such file.
final class RecordMissing<T> extends RecordRead<T> {
  const RecordMissing();

  @override
  String toString() => 'RecordMissing';
}

/// The file holds a valid record.
final class RecordFound<T> extends RecordRead<T> {
  const RecordFound(this.record);

  final T record;

  @override
  String toString() => 'RecordFound($record)';
}

/// The file exists but cannot be taken as a record: it cannot be read,
/// is empty or torn, is not UTF-8 or JSON, or its fields are wrong.
final class RecordUnreadable<T> extends RecordRead<T> {
  const RecordUnreadable(this.reason);

  /// For diagnostics, not for the user.
  final String reason;

  @override
  String toString() => 'RecordUnreadable($reason)';
}

/// The file holds a record from a newer Plumo.
final class RecordFromNewerVersion<T> extends RecordRead<T> {
  const RecordFromNewerVersion(this.version);

  final int version;

  @override
  String toString() => 'RecordFromNewerVersion($version)';
}

/// Reads the record in [file] with [decode], one of the records'
/// `fromJson`. Never throws.
Future<RecordRead<T>> readRecord<T>(
  File file,
  T Function(Object? json) decode,
) async {
  final List<int> bytes;
  try {
    switch (await FileSystemEntity.type(file.path)) {
      case FileSystemEntityType.notFound:
        return RecordMissing<T>();
      case FileSystemEntityType.file:
        break;
      default:
        // A folder in the file's place is not "no record": reading it as
        // missing could start a setup as if Plumo were new here.
        return RecordUnreadable<T>('not a file');
    }
    bytes = await file.readAsBytes();
  } on FileSystemException catch (error) {
    return RecordUnreadable<T>('cannot read: ${error.message}');
  }
  if (bytes.isEmpty) {
    return RecordUnreadable<T>('empty');
  }
  final Object? json;
  try {
    // The decoder skips a leading byte-order mark, which an editor such as
    // Notepad may add to a file edited by hand; Plumo never writes one.
    json = jsonDecode(const Utf8Decoder().convert(bytes));
  } on FormatException catch (error) {
    // Invalid UTF-8, or JSON cut off by an interrupted write.
    return RecordUnreadable<T>('not a JSON record: ${error.message}');
  }
  try {
    return RecordFound<T>(decode(json));
  } on DataRootRecordFromNewerVersion catch (newer) {
    return RecordFromNewerVersion<T>(newer.version);
  } on DataRootRecordUnreadable catch (problem) {
    return RecordUnreadable<T>(problem.reason);
  }
}

/// Writes [json], a record's `toJson`, to [file] atomically, then makes
/// the rename durable with [syncDirectory] where the platform has one
/// (ADR-013, section 10). The folder must exist. Throws
/// [FileSystemException]; [file] then keeps its previous content.
Future<void> writeRecord(
  File file,
  Map<String, Object?> json, {
  FileFlush? flush,
  DirectorySync? syncDirectory,
}) async {
  final String text = const JsonEncoder.withIndent('  ').convert(json);
  final List<int> bytes = utf8.encode('$text\n');
  if (flush == null) {
    await writeFileAtomically(file, bytes);
  } else {
    await writeFileAtomically(file, bytes, flush: flush);
  }
  await syncDirectory?.call(file.parent);
}
