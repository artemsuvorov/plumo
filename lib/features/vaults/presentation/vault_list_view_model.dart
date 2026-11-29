import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../links/application/link_offer_store.dart';
import '../../links/application/vault_scanner.dart';
import '../../links/application/link_update_journals.dart';
import '../../notes/application/note_service.dart';
import '../../search/application/note_catalog.dart';
import '../application/serialized_vault_storage.dart';
import '../application/vault_service.dart';
import '../domain/vault.dart';
import '../domain/vault_path.dart';
import '../domain/vault_registry.dart';
import '../domain/vault_storage.dart';

sealed class VaultListState {
  const VaultListState();
}

final class VaultListLoading extends VaultListState {
  const VaultListLoading();
}

final class VaultListLoaded extends VaultListState {
  const VaultListLoaded(this.vaults);

  final List<VaultSummary> vaults;
}

final class VaultListFailed extends VaultListState {
  const VaultListFailed(this.message);

  final String message;
}

/// Outcome of a user action: done, or a message to show.
sealed class VaultActionResult<T> {
  const VaultActionResult();
}

final class VaultActionDone<T> extends VaultActionResult<T> {
  const VaultActionDone(this.value);

  final T value;
}

final class VaultActionFailed<T> extends VaultActionResult<T> {
  const VaultActionFailed(this.message);

  final String message;
}

/// State and actions for the list of registered vaults.
/// Gives an opened vault its note catalog (the app's index). [rootPath] is
/// the vault's folder on this device.
typedef NoteCatalogOpener = Future<NoteCatalog> Function(
  Vault vault,
  String rootPath,
  SerializedVaultStorage storage,
);

/// Called once a vault's notes are open, for what else runs over them,
/// such as sync.
typedef VaultOpened = Future<void> Function(
  VaultId vault,
  SerializedVaultStorage storage,
  NoteService notes,
);

/// Why a path of a vault may not be renamed, moved, or deleted now.
typedef RelocationGuard = Future<String?> Function(
  SerializedVaultStorage storage,
  VaultPath path,
);

class VaultListViewModel extends ChangeNotifier {
  VaultListViewModel(
    this._service, {
    this._openCatalog,
    this._linkJournals,
    this._linkOffers,
    this._scannerFor,
    this._onOpened,
    this._relocationGuard,
  });

  final VaultService _service;

  /// Without one, notes are listed by walking the folders.
  final NoteCatalogOpener? _openCatalog;

  /// Where link updates are recorded (ADR-013). Without it, there are no
  /// link updates.
  final LinkUpdateJournals? _linkJournals;

  /// Where renames and moves whose links wait for the user are kept
  /// across restarts. Without it, they last for the session.
  final LinkOfferStore? _linkOffers;

  /// Reads a vault for link updates, given its folder on this device.
  /// Without it, on the calling isolate.
  final VaultScannerFactory? _scannerFor;

  /// Runs once for each vault whose notes open.
  final VaultOpened? _onOpened;

  /// Refuses renames, moves, and deletions where sync says so.
  final RelocationGuard? _relocationGuard;
  final Expando<NoteService> _noteServices = Expando<NoteService>();

  VaultListState _state = const VaultListLoading();
  VaultListState get state => _state;

  bool _disposed = false;

  Future<void> load() async {
    try {
      _setState(VaultListLoaded(await _service.listVaults()));
    } on RegistryUnreadable catch (error) {
      _setState(
        VaultListFailed(
          'The list of vaults could not be read. Your notes are not '
          'affected. (${error.detail})',
        ),
      );
    }
  }

  final StreamController<VaultId> _openRequests =
      StreamController<VaultId>.broadcast();

  /// Vaults something asked to show, such as "Open the vault that already
  /// syncs with this" (owner, 2026-11-29); the shell shows each as if the
  /// user had chosen it.
  Stream<VaultId> get openRequests => _openRequests.stream;

  /// Asks the shell to show [vault].
  void requestOpen(VaultId vault) {
    if (!_disposed) {
      _openRequests.add(vault);
    }
  }

  Future<VaultActionResult<Vault>> createVault(String name) =>
      _act(() => _service.createVault(name));

  /// Puts an existing vault folder back in the list, as it is.
  Future<VaultActionResult<Vault>> registerAppFolder(String name) =>
      _act(() => _service.registerAppFolder(name));

  Future<VaultActionResult<Vault>> addExistingFolder(String path) =>
      _act(() => _service.addExistingFolder(path));

  Future<VaultActionResult<void>> removeVault(VaultId id) =>
      _act(() => _service.removeVault(id));

  /// The full system location of [path] in [vault], for "Copy path".
  String describeEntry(Vault vault, VaultPath path) =>
      _service.describeEntry(vault, path);

  /// Whether "Show in Explorer" can be offered.
  bool get canReveal => _service.canReveal;

  Future<VaultActionResult<void>> reveal(Vault vault, VaultPath path) =>
      _act(() => _service.reveal(vault, path), reload: false);

  /// Opens a vault for browsing and editing. Does not change the list
  /// state. A vault always gets the same [NoteService], because the vault
  /// service hands out one storage per vault.
  Future<VaultActionResult<NoteService>> openVault(VaultId id) {
    return _act(() async {
      final SerializedVaultStorage storage = await _service.openVault(id);
      final NoteService? known = _noteServices[storage];
      if (known != null) {
        return known;
      }
      final NoteService notes = _noteServices[storage] = NoteService(
        storage,
        catalog: await _catalogOf(id, storage),
        linkJournals: _linkJournals,
        vault: id.value,
        linkOffers: _linkOffers,
        // Renames and moves read the whole vault; off the UI isolate in
        // the app.
        relocationGuard: switch (_relocationGuard) {
          final RelocationGuard guard => (VaultPath p) => guard(storage, p),
          null => null,
        },
        linkScanner: switch ((_scannerFor, await _service.vaultWithId(id))) {
          (final VaultScannerFactory make, final Vault vault) => make(
            _service.describeEntry(vault, VaultPath.root),
          ),
          _ => null,
        },
      );
      // Renames and moves whose links were not decided on before the app
      // last closed (ADR-011, section 8).
      await notes.loadLinkOffers();
      await _onOpened?.call(id, storage, notes);
      return notes;
    }, reload: false);
  }

  /// The vault's index, or null (walk the folders) when there is none or
  /// it cannot be started: the vault opens either way.
  Future<NoteCatalog?> _catalogOf(
    VaultId id,
    SerializedVaultStorage storage,
  ) async {
    final NoteCatalogOpener? open = _openCatalog;
    final Vault? vault = await _service.vaultWithId(id);
    if (open == null || vault == null) {
      return null;
    }
    try {
      return await open(
        vault,
        _service.describeEntry(vault, VaultPath.root),
        storage,
      );
    } on Exception {
      return null;
    }
  }

  Future<VaultActionResult<T>> _act<T>(
    Future<T> Function() action, {
    bool reload = true,
  }) async {
    VaultActionResult<T> result;
    try {
      result = VaultActionDone<T>(await action());
    } on VaultActionRejected catch (error) {
      result = VaultActionFailed<T>(error.message);
    } on StorageFailure catch (error) {
      result = VaultActionFailed<T>(error.message);
    } on RegistryUnreadable {
      result = VaultActionFailed<T>('The list of vaults could not be read.');
    }
    if (reload || result is VaultActionFailed<T>) {
      await load();
    }
    return result;
  }

  void _setState(VaultListState state) {
    if (_disposed) {
      return;
    }
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_openRequests.close());
    super.dispose();
  }
}
