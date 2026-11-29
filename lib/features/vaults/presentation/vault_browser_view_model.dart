import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../notes/application/note_service.dart';
import '../application/listing_refresh.dart';
import '../domain/vault_change.dart';
import '../domain/vault_path.dart';
import '../domain/vault_storage.dart';
import '../domain/visible_entries.dart' as domain;
import 'vault_list_view_model.dart';

sealed class VaultBrowserState {
  const VaultBrowserState();
}

final class VaultBrowserLoading extends VaultBrowserState {
  const VaultBrowserLoading();
}

final class VaultBrowserLoaded extends VaultBrowserState {
  const VaultBrowserLoaded(this.entries);

  /// Folders first, then Markdown notes, each sorted by name.
  final List<VaultEntry> entries;
}

final class VaultBrowserFailed extends VaultBrowserState {
  const VaultBrowserFailed(this.message);

  final String message;
}

/// Listing of one folder in a vault, and the actions on its entries.
class VaultBrowserViewModel extends ChangeNotifier {
  VaultBrowserViewModel(this.notes, this.directory) {
    // Whatever changes this folder, the listing follows (F7).
    _follow = ListingRefresh(
      notes.changes,
      affects: _affects,
      refresh: () async {
        if (!_disposed && _state is! VaultBrowserLoading) {
          await load();
        }
      },
    );
  }

  final NoteService notes;
  final VaultPath directory;
  late final ListingRefresh _follow;

  bool _affects(VaultChange change) => switch (_state) {
    VaultBrowserLoaded(:final List<VaultEntry> entries) => changesListing(
      change,
      directory,
      (VaultPath entry) => entries.any((VaultEntry e) => e.path == entry),
    ),
    // A failed listing is tried again on any change inside the folder.
    VaultBrowserFailed() => true,
    VaultBrowserLoading() => false,
  };

  VaultBrowserState _state = const VaultBrowserLoading();
  VaultBrowserState get state => _state;

  bool _disposed = false;

  Future<void> load() async {
    try {
      final List<VaultEntry> entries = await notes.storage.list(directory);
      _setState(VaultBrowserLoaded(visibleEntries(entries)));
    } on StorageFailure catch (failure) {
      _setState(VaultBrowserFailed(failure.message));
    }
  }

  /// Creates an empty Untitled note in this folder.
  Future<VaultActionResult<VaultPath>> createNote() =>
      _act(() => notes.createUntitledNote(directory));

  /// Creates an empty New folder in this folder, to be named in place.
  Future<VaultActionResult<VaultPath>> createFolder() =>
      _act(() => notes.createUntitledFolder(directory));

  /// Renames a note (by title) or a folder shown in this folder.
  Future<VaultActionResult<VaultPath>> rename(VaultEntry entry, String name) =>
      _act(() => notes.rename(entry.path, name));

  /// Moves a note or folder shown in this folder into [destination].
  Future<VaultActionResult<VaultPath>> move(
    VaultEntry entry,
    VaultPath destination,
  ) => _act(() => notes.move(entry.path, destination));

  /// What deleting [entry] would destroy, for the confirmation dialog.
  /// Does not change this view model's state.
  Future<VaultActionResult<DeletionImpact>> deletionImpact(
    VaultEntry entry,
  ) async {
    try {
      return VaultActionDone<DeletionImpact>(
        await notes.deletionImpact(entry.path),
      );
    } on StorageFailure catch (failure) {
      return VaultActionFailed<DeletionImpact>(failure.message);
    }
  }

  /// Permanently deletes a note or folder shown in this folder.
  Future<VaultActionResult<void>> delete(VaultEntry entry) =>
      _act(() => notes.delete(entry.path));

  /// The visible folders directly inside [folder], for choosing a
  /// destination. Does not change this view model's state.
  Future<VaultActionResult<List<VaultPath>>> subfolders(
    VaultPath folder,
  ) async {
    try {
      final List<VaultEntry> entries = await notes.storage.list(folder);
      return VaultActionDone<List<VaultPath>>(<VaultPath>[
        for (final VaultEntry entry in visibleEntries(entries))
          if (entry.isDirectory) entry.path,
      ]);
    } on StorageFailure catch (failure) {
      return VaultActionFailed<List<VaultPath>>(failure.message);
    }
  }

  /// Runs [action], turns its failures into a message, and reloads the
  /// listing either way so it shows what is really on disk.
  Future<VaultActionResult<T>> _act<T>(Future<T> Function() action) async {
    VaultActionResult<T> result;
    try {
      result = VaultActionDone<T>(await action());
    } on NoteActionRejected catch (error) {
      result = VaultActionFailed<T>(error.message);
    } on StorageFailure catch (error) {
      result = VaultActionFailed<T>(error.message);
    }
    await load();
    return result;
  }

  /// The entries the browser shows; see [visibleEntries].
  static List<VaultEntry> visibleEntries(List<VaultEntry> entries) =>
      domain.visibleEntries(entries);

  void _setState(VaultBrowserState state) {
    if (_disposed) {
      return;
    }
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_follow.close());
    super.dispose();
  }
}
