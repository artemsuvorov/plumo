import 'package:flutter/foundation.dart';

import '../domain/vault_path.dart';
import '../domain/vault_storage.dart';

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

/// Read-only listing of one folder in a vault.
class VaultBrowserViewModel extends ChangeNotifier {
  VaultBrowserViewModel(this.storage, this.directory);

  final VaultStorage storage;
  final VaultPath directory;

  VaultBrowserState _state = const VaultBrowserLoading();
  VaultBrowserState get state => _state;

  bool _disposed = false;

  Future<void> load() async {
    try {
      final List<VaultEntry> entries = await storage.list(directory);
      _setState(VaultBrowserLoaded(visibleEntries(entries)));
    } on StorageFailure catch (failure) {
      _setState(VaultBrowserFailed(failure.message));
    }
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
