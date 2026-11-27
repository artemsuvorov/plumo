import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../../../core/directory_sync.dart';
import '../../../core/write_gate.dart';
import '../application/link_update_journals.dart';
import '../domain/link_update.dart';

/// Journals as files: `<root>/<vault id>/<update id>.json`, each written
/// atomically, and quarantined records in `<root>/<vault id>/quarantine/`
/// (ADR-013, sections 3 and 7).
final class FileLinkUpdateJournals implements LinkUpdateJournals {
  FileLinkUpdateJournals(
    this._root, {
    Future<void> Function(File target, List<int> bytes)? write,
    DirectorySync? syncDirectory,
    DateTime Function()? now,
    Future<void> Function(File file)? deleteFile,
  }) : _write = write ?? writeFileAtomically,
       _sync = syncDirectory,
       _now = now ?? DateTime.now,
       _deleteFile = deleteFile ?? _delete;

  final Directory _root;

  /// How a journal file is written; only tests replace it, to make the
  /// flush fail.
  final Future<void> Function(File target, List<int> bytes) _write;

  /// Makes a folder's entries durable after a file was published in it
  /// (Android). Null where the platform's guarantee does not include power
  /// loss (Windows; ADR-013, section 10).
  final DirectorySync? _sync;
  final DateTime Function() _now;

  /// How a quarantined journal's original is removed; only tests replace
  /// it, to make that fail.
  final Future<void> Function(File file) _deleteFile;

  static Future<void> _delete(File file) => file.delete();

  final WriteGate _gate = WriteGate();

  /// Stops new writes and waits for those in flight, for a data-root move
  /// (ADR-016). A write after it throws [StoreClosedForMove]; sweeps are
  /// skipped.
  Future<void> closeForMove() => _gate.close();

  /// The journals in [root] that cannot be read, as `<vault>/<file>`, with
  /// why. Reads only: unlike [list], it removes no leftover temporary
  /// file, and quarantined records, kept as they are, are not checked.
  static Future<Map<String, String>> problemsIn(Directory root) async {
    final Map<String, String> problems = <String, String>{};
    if (!await root.exists()) {
      return problems;
    }
    await for (final FileSystemEntity folder in root.list()) {
      if (folder is! Directory) {
        continue;
      }
      final String vault = p.basename(folder.path);
      await for (final FileSystemEntity entry in folder.list()) {
        final String name = p.basename(entry.path);
        if (entry is! File || !name.endsWith(_extension)) {
          continue;
        }
        final String id = name.substring(0, name.length - _extension.length);
        try {
          final LinkUpdateJournal journal = LinkUpdateJournal.decode(
            await entry.readAsString(),
          );
          if (journal.id != id || journal.vault != vault) {
            problems['$vault/$name'] = 'it belongs to another update';
          }
        } on Object catch (error) {
          problems['$vault/$name'] = '$error';
        }
      }
    }
    return problems;
  }

  static const String _extension = '.json';

  /// The folder of quarantined records, inside a vault's folder.
  static const String quarantineFolder = 'quarantine';

  Directory _folderOf(String vault) => Directory(p.join(_root.path, vault));

  /// Where the records of [vault] that could not be read are kept.
  Directory quarantineOf(String vault) =>
      Directory(p.join(_folderOf(vault).path, quarantineFolder));

  File _fileOf(String vault, String id) =>
      File(p.join(_folderOf(vault).path, '$id$_extension'));

  @override
  Future<List<StoredJournal>> list(String vault) async {
    final Directory folder = _folderOf(vault);
    if (!folder.existsSync()) {
      return const <StoredJournal>[];
    }
    final List<StoredJournal> found = <StoredJournal>[];
    final List<FileSystemEntity> entries = folder.listSync()
      ..sort(
        (FileSystemEntity a, FileSystemEntity b) => a.path.compareTo(b.path),
      );
    for (final FileSystemEntity entry in entries) {
      final String name = p.basename(entry.path);
      if (entry is! File) {
        continue;
      }
      if (name.endsWith(atomicWriteTempSuffix)) {
        // Left by a write that was interrupted before its rename; the
        // journal it was replacing, if any, is intact.
        try {
          entry.deleteSync();
        } on FileSystemException {
          // Harmless; tried again next time.
        }
        continue;
      }
      if (!name.endsWith(_extension)) {
        continue;
      }
      final String id = name.substring(0, name.length - _extension.length);
      try {
        final LinkUpdateJournal journal = LinkUpdateJournal.decode(
          await entry.readAsString(),
        );
        found.add(
          journal.id == id && journal.vault == vault
              ? ReadableJournal(journal)
              : UnreadableJournal(id, 'It belongs to another update.'),
        );
      } on JournalUnreadable catch (error) {
        found.add(UnreadableJournal(id, 'It cannot be read: ${error.reason}.'));
      } on FileSystemException catch (error) {
        found.add(
          UnreadableJournal(id, 'It cannot be read: ${_describe(error)}.'),
        );
      } on FormatException {
        found.add(UnreadableJournal(id, 'It is not UTF-8 text.'));
      }
    }
    return found;
  }

  /// Writes the journal atomically and, where the platform has one, syncs
  /// the folders it is in, so the journal is durable before any note is
  /// written. Any failure throws [JournalWriteFailed], which stops the
  /// update before its notes.
  @override
  Future<void> save(LinkUpdateJournal journal) =>
      _gate.run(() => _save(journal));

  Future<void> _save(LinkUpdateJournal journal) async {
    final File file = _fileOf(journal.vault, journal.id);
    final bool existed = file.existsSync();
    try {
      await _createFolders(_folderOf(journal.vault));
      await _write(file, utf8.encode(journal.encode()));
    } on FileSystemException catch (error) {
      throw JournalWriteFailed(
        'The record of the link update could not be saved: '
        '${_describe(error)}.',
      );
    }
    try {
      await _sync?.call(_folderOf(journal.vault));
    } on FileSystemException catch (error) {
      if (!existed) {
        // Not durable, so not used: no note is written for it. Removing it
        // keeps the next open from showing an update that changed nothing.
        try {
          await file.delete();
        } on FileSystemException {
          // Then it shows as interrupted with every note unchanged.
        }
      }
      throw JournalWriteFailed(
        'The record of the link update could not be made durable: '
        '${_describe(error)}.',
      );
    }
  }

  /// Creates [folder] and its missing parents, syncing each parent whose
  /// entries changed, so the new folders survive a power loss too.
  Future<void> _createFolders(Directory folder) async {
    final List<Directory> missing = <Directory>[];
    for (
      Directory d = folder;
      !d.existsSync() && d.parent.path != d.path;
      d = d.parent
    ) {
      missing.add(d);
    }
    for (final Directory d in missing.reversed) {
      await d.create();
      await _sync?.call(d.parent);
    }
  }

  @override
  Future<void> delete(String vault, String id) =>
      _gate.run(() => _deleteJournal(vault, id));

  Future<void> _deleteJournal(String vault, String id) async {
    final File file = _fileOf(vault, id);
    try {
      if (file.existsSync()) {
        await file.delete();
      }
      final Directory folder = _folderOf(vault);
      if (folder.existsSync() && folder.listSync().isEmpty) {
        await folder.delete();
      }
    } on FileSystemException catch (error) {
      throw JournalWriteFailed(
        'The record of the link update could not be deleted: '
        '${_describe(error)}.',
      );
    }
  }

  /// Moves journal [id] of [vault] aside, byte for byte, into the vault's
  /// quarantine folder, and returns where it is now kept. Quarantined
  /// records are never acted on and never deleted by the app.
  ///
  /// The copy is created exclusively (never over another file), written,
  /// flushed, read back and compared, and its folder synced, before the
  /// original is removed. If any step fails, the original stays where it
  /// was, still active, and this throws [JournalWriteFailed].
  @override
  Future<String> quarantine(String vault, String id) =>
      _gate.run(() => _quarantine(vault, id));

  Future<String> _quarantine(String vault, String id) async {
    final File original = _fileOf(vault, id);
    final File copy;
    try {
      final List<int> bytes = await original.readAsBytes();
      final Directory folder = quarantineOf(vault);
      await _createFolders(folder);
      copy = await _createUnique(folder, id);
      try {
        await _writeAndFlush(copy, bytes);
        if (!_same(await copy.readAsBytes(), bytes)) {
          throw FileSystemException('The copy does not match', copy.path);
        }
        await _sync?.call(folder);
      } on FileSystemException {
        // An incomplete copy is not a quarantined record.
        try {
          await copy.delete();
        } on FileSystemException {
          // Left behind; it never counts as active.
        }
        rethrow;
      }
    } on FileSystemException catch (error) {
      throw JournalWriteFailed(
        'The record could not be moved aside, so it stays in place: '
        '${_describe(error)}.',
      );
    }
    try {
      await _deleteFile(original);
    } on FileSystemException catch (error) {
      throw JournalWriteFailed(
        'A copy of the record was kept at ${copy.path}, but the record '
        'itself could not be removed, so it stays in place: '
        '${_describe(error)}.',
      );
    }
    try {
      await _sync?.call(_folderOf(vault));
    } on FileSystemException {
      // The copy is durable. If the removal is lost, the record is active
      // again, which is the safe side.
    }
    return copy.path;
  }

  /// A new, empty file in [folder] named after [id] and the time, with a
  /// number added while the name is taken. Never opens an existing file.
  Future<File> _createUnique(Directory folder, String id) async {
    final String stamp = _now().toUtc().toIso8601String().replaceAll(
      RegExp('[-:.]'),
      '',
    );
    for (int n = 0; ; n++) {
      final String name = n == 0
          ? '$id.$stamp$_extension'
          : '$id.$stamp-$n$_extension';
      final File file = File(p.join(folder.path, name));
      try {
        return await file.create(exclusive: true);
      } on FileSystemException {
        if (!file.existsSync() || n > 1000) {
          rethrow;
        }
        // Taken: try the next number.
      }
    }
  }

  static Future<void> _writeAndFlush(File file, List<int> bytes) async {
    final RandomAccessFile open = await file.open(mode: FileMode.write);
    try {
      await open.writeFrom(bytes);
      await open.flush();
    } finally {
      await open.close();
    }
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  static String _describe(FileSystemException error) {
    final OSError? os = error.osError;
    if (os != null && os.message.isNotEmpty) {
      return os.message;
    }
    return os == null
        ? error.message
        : '${error.message} (error ${os.errorCode})';
  }

  /// Why [vault] cannot be removed from the app now, or null when it can
  /// (ADR-013, section 8). An active journal, readable or not, may hold
  /// the only copy of some notes' original contents. Quarantined records
  /// do not block removal, and removal never deletes them.
  String? removalBlockReason(String vault) => hasAny(vault)
      ? 'This vault has a link update that is not dismissed, and the app '
            'keeps the original contents of its notes until then. Open the '
            'vault, then finish, undo, or dismiss the update first.'
      : null;

  /// Whether [vault] has an active journal, readable or not. Quarantined
  /// records do not count.
  bool hasAny(String vault) {
    final Directory folder = _folderOf(vault);
    return folder.existsSync() &&
        folder.listSync().any(
          (FileSystemEntity e) => e is File && e.path.endsWith(_extension),
        );
  }
}
