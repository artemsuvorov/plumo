import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../application/link_update_journals.dart';
import '../domain/link_update.dart';

/// Journals as files: `<root>/<vault id>/<update id>.json`, each written
/// atomically (ADR-013, section 3).
final class FileLinkUpdateJournals implements LinkUpdateJournals {
  FileLinkUpdateJournals(
    this._root, {
    Future<void> Function(File target, List<int> bytes)? write,
  }) : _write = write ?? writeFileAtomically;

  final Directory _root;

  /// How a journal file is written; only tests replace it, to make the
  /// flush fail.
  final Future<void> Function(File target, List<int> bytes) _write;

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
        // Left by a write that was interrupted; the journal it was
        // replacing, if any, is intact.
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
          UnreadableJournal(id, 'It cannot be read: ${error.message}.'),
        );
      } on FormatException {
        found.add(UnreadableJournal(id, 'It is not UTF-8 text.'));
      }
    }
    return found;
  }

  @override
  Future<void> save(LinkUpdateJournal journal) async {
    try {
      await _folderOf(journal.vault).create(recursive: true);
      await _write(
        _fileOf(journal.vault, journal.id),
        utf8.encode(journal.encode()),
      );
    } on FileSystemException catch (error) {
      throw JournalWriteFailed(
        'The record of the link update could not be saved: '
        '${error.osError?.message ?? error.message}.',
      );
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
        '${error.osError?.message ?? error.message}.',
      );
    }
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
