import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../../../core/directory_sync.dart';
import '../application/link_update_journals.dart';
import '../domain/link_update.dart';

/// Journals as files: `<root>/<vault id>/<update id>.json`, each written
/// atomically and made durable (ADR-013, section 3).
final class FileLinkUpdateJournals implements LinkUpdateJournals {
  FileLinkUpdateJournals(
    this._root, {
    Future<void> Function(File target, List<int> bytes)? write,
    DirectorySync? syncDirectory,
  }) : _write = write ?? writeFileAtomically,
       _sync = syncDirectory;

  final Directory _root;

  /// How a journal file is written; only tests replace it, to make the
  /// flush fail.
  final Future<void> Function(File target, List<int> bytes) _write;

  /// Makes a folder's entries durable after a file was published in it
  /// (Android). Null where the platform's guarantee does not include power
  /// loss (Windows; ADR-013, section 10).
  final DirectorySync? _sync;

  static const String _extension = '.json';

  Directory _folderOf(String vault) => Directory(p.join(_root.path, vault));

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
  Future<void> save(LinkUpdateJournal journal) async {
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
  Future<void> delete(String vault, String id) async {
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

  static String _describe(FileSystemException error) {
    final OSError? os = error.osError;
    if (os != null && os.message.isNotEmpty) {
      return os.message;
    }
    return os == null
        ? error.message
        : '${error.message} (error ${os.errorCode})';
  }

  /// Whether [vault] has any journal, readable or not.
  bool hasAny(String vault) {
    final Directory folder = _folderOf(vault);
    return folder.existsSync() &&
        folder.listSync().any(
          (FileSystemEntity e) => e is File && e.path.endsWith(_extension),
        );
  }
}
