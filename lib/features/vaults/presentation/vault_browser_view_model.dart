import 'package:flutter/foundation.dart';

import '../../notes/application/note_service.dart';
import '../domain/vault_path.dart';
import '../domain/vault_storage.dart';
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
  VaultBrowserViewModel(this.notes, this.directory);

  final NoteService notes;
  final VaultPath directory;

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

  /// Creates an empty note in this folder.
  Future<VaultActionResult<VaultPath>> createNote(String title) =>
      _act(() => notes.createNote(directory, title));

  /// Creates an empty folder in this folder.
  Future<VaultActionResult<VaultPath>> createFolder(String name) =>
      _act(() => notes.createFolder(directory, name));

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

  /// The entries the browser shows: folders and `.md` files. Hidden entries
  /// (starting with `.`) are left out.
  @visibleForTesting
  static List<VaultEntry> visibleEntries(List<VaultEntry> entries) {
    final List<VaultEntry> visible = entries
        .where(
          (VaultEntry e) =>
              !e.path.name.startsWith('.') &&
              (e.isDirectory || e.path.extension == '.md'),
        )
        .toList();
    visible.sort((VaultEntry a, VaultEntry b) {
      if (a.isDirectory != b.isDirectory) {
        return a.isDirectory ? -1 : 1;
      }
      final int byName = a.path.name.toLowerCase().compareTo(
        b.path.name.toLowerCase(),
      );
      return byName != 0 ? byName : a.path.name.compareTo(b.path.name);
    });
    return visible;
  }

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
    super.dispose();
  }
}
