import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/entry_name.dart';
import 'note_document.dart';

/// A note or folder action the user asked for that cannot be done as
/// requested. [message] can be shown as it is.
final class NoteActionRejected implements Exception {
  const NoteActionRejected(this.message);

  final String message;

  @override
  String toString() => 'NoteActionRejected: $message';
}

/// What deleting a note or folder would destroy, for the confirmation.
final class DeletionImpact {
  const DeletionImpact({
    required this.isFolder,
    required this.containedItems,
    required this.unsavedOpenNotes,
  });

  final bool isFolder;

  /// Files and folders inside a folder, at any depth, including ones the
  /// browser does not show. 0 for a note.
  final int containedItems;

  /// Open notes at or below the path whose latest edits are not on disk.
  final int unsavedOpenNotes;
}

/// The lifecycle of notes and folders in one vault.
///
/// There is one service per vault. Every operation that checks before it
/// changes something runs as one exclusive step of the vault's write queue
/// (see [SerializedVaultStorage.barrier]).
///
/// Methods throw [NoteActionRejected] for rule violations and
/// [StorageFailure] for storage problems.
class NoteService {
  NoteService(this._storage);

  final SerializedVaultStorage _storage;

  /// The notes currently open for editing.
  final List<NoteDocument> _open = <NoteDocument>[];

  /// Read access to the vault's files, for listing.
  VaultStorage get storage => _storage;

  /// Renames the note or folder at [path] to [newName] (a note title or a
  /// folder name) and returns its new path. See [move] for open notes.
  Future<VaultPath> rename(VaultPath path, String newName) async {
    final VaultEntry? entry = path.isRoot ? null : await _storage.stat(path);
    if (entry == null) {
      throw EntryNotFound(path);
    }
    final String name = _validated(
      () =>
          entry.isDirectory ? folderNameFor(newName) : noteFileNameFor(newName),
    );
    return _relocate(path, path.parent.child(name));
  }

  /// Moves the note or folder at [path] into [destinationFolder], keeping
  /// its name, and returns its new path.
  ///
  /// Every open note at or below [path] is saved first; if one cannot be
  /// saved, the move is refused and nothing changes. Afterwards those open
  /// notes continue at their new paths.
  Future<VaultPath> move(VaultPath path, VaultPath destinationFolder) async {
    if (path.isRoot) {
      throw EntryNotFound(path);
    }
    if (destinationFolder.isWithin(path)) {
      throw const NoteActionRejected('A folder cannot be moved into itself.');
    }
    return _relocate(path, destinationFolder.child(path.name));
  }

  /// What [delete] of [path] would destroy. Ask this before confirming.
  Future<DeletionImpact> deletionImpact(VaultPath path) async {
    final VaultEntry? entry = path.isRoot ? null : await _storage.stat(path);
    if (entry == null) {
      throw EntryNotFound(path);
    }
    return DeletionImpact(
      isFolder: entry.isDirectory,
      containedItems: entry.isDirectory ? await _countBelow(path) : 0,
      unsavedOpenNotes: _openWithin(path)
          .where((NoteDocument d) => d.hasUnsavedChanges)
          .length,
    );
  }

  /// Permanently deletes the note or folder at [path], a folder with
  /// everything in it. There is no trash (M2 decision; see
  /// `docs/09-milestones.md`), so callers confirm with the user first.
  ///
  /// Open notes at or below [path] are ended and their unsaved edits and
  /// pending saves dropped, so autosave cannot recreate a deleted file.
  Future<void> delete(VaultPath path) async {
    if (path.isRoot) {
      throw EntryNotFound(path);
    }
    await _storage.barrier((VaultStorage inner) async {
      await inner.delete(path, recursive: true);
      for (final NoteDocument document in _openWithin(path)) {
        document.markGone();
        _open.remove(document);
      }
    });
  }

  Future<int> _countBelow(VaultPath folder) async {
    int count = 0;
    for (final VaultEntry entry in await _storage.list(folder)) {
      count++;
      if (entry.isDirectory) {
        count += await _countBelow(entry.path);
      }
    }
    return count;
  }

  Future<VaultPath> _relocate(VaultPath from, VaultPath to) async {
    if (from == to) {
      return from;
    }
    for (final NoteDocument document in _openWithin(from)) {
      if (!await document.flush()) {
        throw NoteActionRejected(
          '"${noteTitleOf(document.path)}" is open and has changes that '
          'could not be saved. Resolve that first.',
        );
      }
    }
    return _storage.barrier((VaultStorage inner) async {
      await _ensureNameFree(inner, to.parent, to.name, except: from);
      await inner.move(from, to);
      // Still inside the exclusive step: a save queued behind it already
      // sees the new path. Text typed since the flush above is saved there.
      for (final NoteDocument document in _openWithin(from)) {
        document.retarget(_rebased(document.path, from, to));
      }
      return to;
    });
  }

  /// [path], which is [from] or inside it, expressed relative to [to].
  static VaultPath _rebased(VaultPath path, VaultPath from, VaultPath to) {
    VaultPath result = to;
    for (final String segment in path.segments.skip(from.segments.length)) {
      result = result.child(segment);
    }
    return result;
  }

  /// The open notes at [path] or, when it is a folder, anywhere below it.
  List<NoteDocument> _openWithin(VaultPath path) => <NoteDocument>[
    for (final NoteDocument document in _open)
      if (document.path.isWithin(path)) document,
  ];

  /// Opens [note] for editing. A note that is already open is returned as
  /// the same document, so a file never has two autosaves.
  ///
  /// The caller owns the document until it passes it to [close]. Throws
  /// [StorageFailure], in particular [InvalidTextEncoding] for a file that
  /// is not UTF-8 text.
  Future<NoteDocument> open(VaultPath note) async {
    final NoteDocument? already = _documentAt(note);
    if (already != null) {
      return already;
    }
    final NoteDocument loaded = await NoteDocument.load(_storage, note);
    final NoteDocument? openedMeanwhile = _documentAt(note);
    if (openedMeanwhile != null) {
      loaded.dispose();
      return openedMeanwhile;
    }
    _open.add(loaded);
    return loaded;
  }

  /// Saves [document] (unless [discard] is set) and releases it. Completes
  /// with false when unsaved changes were dropped: either on request, or
  /// because the save failed. Callers that must not lose text check
  /// [NoteDocument.flush] before closing.
  Future<bool> close(NoteDocument document, {bool discard = false}) async {
    final bool saved = !discard && await document.flush();
    final bool nothingLost = saved || !document.hasUnsavedChanges;
    _open.remove(document);
    document.dispose();
    return nothingLost;
  }

  NoteDocument? _documentAt(VaultPath note) {
    for (final NoteDocument document in _open) {
      if (document.path == note) {
        return document;
      }
    }
    return null;
  }

  /// Creates an empty note titled [title] in [folder] and returns its path.
  Future<VaultPath> createNote(VaultPath folder, String title) async {
    final String name = _validated(() => noteFileNameFor(title));
    return _storage.barrier((VaultStorage inner) async {
      await _ensureNameFree(inner, folder, name);
      final VaultPath note = folder.child(name);
      await inner.writeBytes(note, const <int>[], overwrite: false);
      return note;
    });
  }

  /// Creates an empty note in [folder] without asking for a title:
  /// `Untitled.md`, or `Untitled 2.md` and so on when that is taken.
  /// Returns its path. The user renames it later if they want to.
  Future<VaultPath> createUntitledNote(VaultPath folder) {
    return _storage.barrier((VaultStorage inner) async {
      final String name = await _freeName(
        inner,
        folder,
        (int n) => noteFileNameFor(
          n == 1 ? untitledNoteTitle : '$untitledNoteTitle $n',
        ),
      );
      final VaultPath note = folder.child(name);
      await inner.writeBytes(note, const <int>[], overwrite: false);
      return note;
    });
  }

  /// Creates an empty folder in [parent] without asking for a name:
  /// `New folder`, or `New folder 2` and so on. Returns its path.
  Future<VaultPath> createUntitledFolder(VaultPath parent) {
    return _storage.barrier((VaultStorage inner) async {
      final String name = await _freeName(
        inner,
        parent,
        (int n) => n == 1 ? untitledFolderName : '$untitledFolderName $n',
      );
      final VaultPath folder = parent.child(name);
      await inner.createDirectory(folder);
      return folder;
    });
  }

  /// The first [candidate] name, numbered from 1, that no entry of
  /// [folder] uses in any letter case.
  static Future<String> _freeName(
    VaultStorage storage,
    VaultPath folder,
    String Function(int n) candidate,
  ) async {
    final List<VaultEntry> entries = await storage.list(folder);
    for (int n = 1; ; n++) {
      final String name = candidate(n);
      if (!entries.any(
        (VaultEntry e) => sameNameIgnoringCase(e.path.name, name),
      )) {
        return name;
      }
    }
  }

  /// Creates an empty folder named [name] in [parent] and returns its path.
  Future<VaultPath> createFolder(VaultPath parent, String name) async {
    final String folderName = _validated(() => folderNameFor(name));
    return _storage.barrier((VaultStorage inner) async {
      await _ensureNameFree(inner, parent, folderName);
      final VaultPath folder = parent.child(folderName);
      await inner.createDirectory(folder);
      return folder;
    });
  }

  static String _validated(String Function() name) {
    try {
      return name();
    } on InvalidEntryName catch (error) {
      throw NoteActionRejected(error.message);
    }
  }

  /// Rejects [name] when [folder] already has an entry with that name in any
  /// letter case, other than [except]. Applied on every platform, so a vault
  /// never holds two names that Windows could not tell apart.
  static Future<void> _ensureNameFree(
    VaultStorage storage,
    VaultPath folder,
    String name, {
    VaultPath? except,
  }) async {
    for (final VaultEntry entry in await storage.list(folder)) {
      if (entry.path != except && sameNameIgnoringCase(entry.path.name, name)) {
        throw NoteActionRejected(
          '"${entry.path.name}" already exists in this folder.',
        );
      }
    }
  }
}
