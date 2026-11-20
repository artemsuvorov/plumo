import 'dart:async';

import '../../links/application/link_update_journals.dart';
import '../../links/application/link_update_plan.dart';
import '../../links/application/link_updater.dart';
import '../../links/application/relocated_links.dart';
import '../../search/application/note_catalog.dart';
import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/name_key.dart';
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

/// A hold on an open note. Whoever shows a note (a tab, a pane, a screen)
/// holds one lease and releases it once, when it lets go of the note.
final class NoteLease {
  NoteLease._(this._service, this.document);

  final NoteService _service;
  final NoteDocument document;
  bool _released = false;

  /// Lets go of the note. When this was the last lease, the note is saved
  /// (unless [discard]) and closed.
  ///
  /// Completes with false when the note could not be saved: the document
  /// then stays open with its unsaved text, so it is not lost; the next
  /// lease on it shows that text again. With [discard] the edits are
  /// dropped and the document closes. Releasing twice does nothing.
  Future<bool> release({bool discard = false}) {
    if (_released) {
      return Future<bool>.value(true);
    }
    _released = true;
    return _service._release(document, discard: discard);
  }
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
  NoteService(
    this._storage, {
    NoteCatalog? catalog,
    LinkUpdateJournals? linkJournals,
    String vault = '',
    this._linkSources,
  }) : catalog = catalog ?? WalkingNoteCatalog(_storage) {
    if (linkJournals != null) {
      linkUpdates = LinkUpdater(
        storage: _storage,
        journals: linkJournals,
        vault: vault,
        openNotes: _OpenNotesOf(this),
      );
    }
  }

  final SerializedVaultStorage _storage;

  /// The vault's link updates (ADR-013); null where the app keeps no
  /// journals, as in some tests.
  LinkUpdater? linkUpdates;

  /// The notes that link to a note, from the index, or null while it
  /// cannot answer; then every note is looked at.
  final Future<Iterable<VaultPath>?> Function(VaultPath note)? _linkSources;

  final List<LinkUpdateOffer> _linkOffers = <LinkUpdateOffer>[];
  final StreamController<void> _linkOffersChanged =
      StreamController<void>.broadcast();
  Future<void> _offering = Future<void>.value();

  /// Renames and moves whose links wait for the user, newest last
  /// (ADR-011, section 8, step 2).
  List<LinkUpdateOffer> get linkOffers =>
      List<LinkUpdateOffer>.unmodifiable(_linkOffers);

  /// Fires when [linkOffers] changed.
  Stream<void> get linkOffersChanged => _linkOffersChanged.stream;

  /// Completes once the offers for every rename and move so far are known.
  Future<void> linkOffersReady() => _offering;

  /// Forgets [offer]: Leave, or done.
  void dismissLinkOffer(LinkUpdateOffer offer) {
    if (_linkOffers.remove(offer)) {
      _linkOffersChanged.add(null);
    }
  }

  void _addLinkOffer(LinkUpdateOffer offer) {
    _linkOffers.add(offer);
    _linkOffersChanged.add(null);
  }

  /// The update of the links [relocation] broke, planned from the files as
  /// they are now, for the preview. Writes nothing but open notes' saves.
  Future<LinkUpdatePlan> planLinkUpdate(Relocation relocation) =>
      linkUpdates!.plan(
        description: relocation.description,
        notes: relocation.candidates,
        newTargetOf: relocatedTargets(relocation),
      );

  /// The vault just before moving [from] to [to], for its links; null when
  /// there are no link updates or nothing that moves is a note.
  Future<Relocation?> _beforeMove(VaultPath from, VaultPath to) async {
    if (linkUpdates == null) {
      return null;
    }
    try {
      final List<VaultPath> notes = await catalog.notes();
      final List<VaultPath> moving = <VaultPath>[
        for (final VaultPath note in notes)
          if (note.isWithin(from)) note,
      ];
      if (moving.isEmpty) {
        return null;
      }
      Set<VaultPath>? candidates = _linkSources == null ? null : <VaultPath>{};
      for (final VaultPath note in moving) {
        final Iterable<VaultPath>? sources = await _linkSources?.call(note);
        if (sources == null) {
          candidates = null;
          break;
        }
        candidates?.addAll(sources);
      }
      return Relocation(
        from: from,
        to: to,
        notesBefore: notes,
        candidatesBefore: candidates,
      );
    } on StorageFailure catch (failure) {
      _addLinkOffer(
        LinksNotChecked(
          Relocation(from: from, to: to, notesBefore: const <VaultPath>[]),
          failure.message,
        ),
      );
      return null;
    }
  }

  /// After a move: offers to update the links it broke, if any.
  void _offerLinkUpdates(Relocation relocation) {
    _offering = _offering.then((_) async {
      try {
        final LinkUpdatePlan plan = await planLinkUpdate(relocation);
        if (plan.notes.isEmpty && plan.excluded.isEmpty) {
          return;
        }
        _addLinkOffer(
          LinksToUpdate(
            relocation,
            links: plan.linkCount,
            notes: plan.notes.length,
            leftOut: plan.excluded.length,
          ),
        );
      } on StorageFailure catch (failure) {
        _addLinkOffer(LinksNotChecked(relocation, failure.message));
      } on Object catch (error) {
        // Shown, never hidden, and later offers still come.
        _addLinkOffer(
          LinksNotChecked(relocation, 'Something went wrong: $error'),
        );
      }
    });
  }

  /// The vault's notes: from its index in the app, by walking the folders
  /// otherwise.
  final NoteCatalog catalog;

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
        if (!_leases.containsKey(document)) {
          document.dispose();
        }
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
    // Before anything moves: which notes link where (ADR-011, section 8).
    final Relocation? relocation = await _beforeMove(from, to);
    for (final NoteDocument document in _openWithin(from)) {
      if (!await document.flush()) {
        throw NoteActionRejected(
          '"${noteTitleOf(document.path)}" is open and has changes that '
          'could not be saved. Resolve that first.',
        );
      }
    }
    return _storage
        .barrier((VaultStorage inner) async {
          await _ensureNameFree(inner, to.parent, to.name, except: from);
          await inner.move(from, to);
          // Still inside the exclusive step: a save queued behind it already
          // sees the new path. Text typed since the flush above is saved there.
          for (final NoteDocument document in _openWithin(from)) {
            document.retarget(_rebased(document.path, from, to));
          }
          return to;
        })
        .then((VaultPath moved) {
          if (relocation != null) {
            _offerLinkUpdates(relocation);
          }
          return moved;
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

  /// Opens [note] for editing and hands out a lease on it. A note that is
  /// already open gives a lease on the same document, so a file never has
  /// two autosaves, and two tabs or panes on one note share its text.
  ///
  /// The holder keeps the document until it calls [NoteLease.release],
  /// exactly once. Throws [StorageFailure], in particular
  /// [InvalidTextEncoding] for a file that is not UTF-8 text.
  Future<NoteLease> acquire(VaultPath note) async {
    NoteDocument? document = _documentAt(note);
    if (document == null) {
      final NoteDocument loaded = await NoteDocument.load(_storage, note);
      document = _documentAt(note);
      if (document == null) {
        _open.add(loaded);
        document = loaded;
      } else {
        // Opened by another caller while this one was loading.
        loaded.dispose();
      }
    }
    _leases[document] = (_leases[document] ?? 0) + 1;
    return NoteLease._(this, document);
  }

  /// How many leases are out on each document in use.
  final Map<NoteDocument, int> _leases = <NoteDocument, int>{};

  Future<bool> _release(NoteDocument document, {required bool discard}) async {
    final int left = (_leases[document] ?? 1) - 1;
    if (left > 0) {
      _leases[document] = left;
      return true;
    }
    _leases.remove(document);
    if (document.state == SaveState.gone) {
      // Deleted through the app; nothing left to save.
      document.dispose();
      return true;
    }
    if (!discard && !await document.flush() && document.hasUnsavedChanges) {
      // The last holder let go, but the edits are not on disk. The document
      // stays open, autosave keeps retrying, and the next lease on this
      // note gets the same text back. Nothing is dropped silently.
      return false;
    }
    if (_leases.containsKey(document)) {
      // Leased again while saving.
      return true;
    }
    _open.remove(document);
    document.dispose();
    return true;
  }

  /// For a link update: saves [note] if it is open, and says why it must
  /// be left out when its file does not hold what the user sees.
  Future<String?> _settleForLinkUpdate(VaultPath note) async {
    final NoteDocument? document = _documentAt(note);
    if (document == null) {
      return null;
    }
    final bool saved = await document.flush();
    if (!saved ||
        document.hasUnsavedChanges ||
        document.state == SaveState.changedOnDisk) {
      return 'It is open with changes that are not saved.';
    }
    return null;
  }

  /// After a link update wrote [note]: an open document shows the new
  /// text, or asks when it has edits of its own.
  Future<void> _afterLinkUpdate(VaultPath note) async {
    await _documentAt(note)?.checkDisk();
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

  /// Creates an empty note at [target], such as the place a wiki link names
  /// (ADR-011, section 5), and returns its actual path.
  ///
  /// Folders on the way that do not exist yet are created. A folder that
  /// exists under the same name key is used as it is, so `archive/Old.md`
  /// goes into an existing `Archive`. Every name is kept as written. Refuses
  /// with [NoteActionRejected] when the note's name is taken in its folder
  /// or when something on the way is a file; folders created before a
  /// failure stay, empty.
  Future<VaultPath> createNoteAt(VaultPath target) {
    if (target.isRoot) {
      throw const NoteActionRejected('A note needs a name.');
    }
    return _storage.barrier((VaultStorage inner) async {
      VaultPath folder = VaultPath.root;
      for (final String segment in target.parent.segments) {
        final VaultEntry? existing = (await inner.list(folder))
            .where((VaultEntry e) => sameName(e.path.name, segment))
            .firstOrNull;
        if (existing == null) {
          folder = folder.child(segment);
          await inner.createDirectory(folder);
        } else if (existing.isDirectory) {
          folder = existing.path;
        } else {
          throw NoteActionRejected(
            '"${existing.path}" is a file, not a folder.',
          );
        }
      }
      await _ensureNameFree(inner, folder, target.name);
      final VaultPath note = folder.child(target.name);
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
  /// [folder] uses under the same name key (letter case and Unicode form
  /// ignored, see `nameKey`).
  static Future<String> _freeName(
    VaultStorage storage,
    VaultPath folder,
    String Function(int n) candidate,
  ) async {
    final List<VaultEntry> entries = await storage.list(folder);
    for (int n = 1; ; n++) {
      final String name = candidate(n);
      if (!entries.any((VaultEntry e) => sameName(e.path.name, name))) {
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

  /// Rejects [name] when [folder] already has an entry with the same name
  /// key (letter case and Unicode form ignored, see `nameKey`), other than
  /// [except]. Applied on every platform, so a vault never holds two names
  /// that Windows, or a person, could not tell apart.
  static Future<void> _ensureNameFree(
    VaultStorage storage,
    VaultPath folder,
    String name, {
    VaultPath? except,
  }) async {
    for (final VaultEntry entry in await storage.list(folder)) {
      if (entry.path != except && sameName(entry.path.name, name)) {
        throw NoteActionRejected(
          '"${entry.path.name}" already exists in this folder.',
        );
      }
    }
  }
}

/// The open notes of a [NoteService], as a link update needs them.
final class _OpenNotesOf implements OpenNotes {
  _OpenNotesOf(this._service);

  final NoteService _service;

  @override
  Future<String?> settle(VaultPath note) => _service._settleForLinkUpdate(note);

  @override
  Future<void> written(VaultPath note) => _service._afterLinkUpdate(note);
}
