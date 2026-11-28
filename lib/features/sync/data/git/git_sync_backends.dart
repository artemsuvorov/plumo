import 'dart:io';

import '../../../vaults/domain/vault.dart';
import '../../domain/sync_backend.dart';
import '../../domain/sync_binding.dart';
import '../json_sync_bindings.dart';
import 'git_worker.dart';

/// Opens a binding's Git repository on a worker of its own (ADR-014,
/// section 4; ADR-015, section 1): its Git directory beside the binding in
/// the sync area, its vault folder from the registry.
final class GitSyncBackends implements SyncBackends {
  GitSyncBackends(this._bindings, {required this.folderOf, this.caBundle});

  final JsonSyncBindings _bindings;

  /// The vault folder of a registry vault; known only to the composition
  /// root and the adapters.
  final String Function(VaultId vault) folderOf;

  /// The CA bundle libgit2 verifies TLS with on Android; null elsewhere.
  final String? caBundle;

  GitRepositoryLocation _locationOf(SyncBinding b) => GitRepositoryLocation(
    gitDir: _bindings.gitDirOf(b.bindingId),
    vaultRoot: folderOf(b.vault),
    target: b.target,
  );

  @override
  Future<SyncBackend> create(SyncBinding binding) =>
      GitWorker.open(_locationOf(binding), create: true, caBundle: caBundle);

  @override
  Future<SyncBackend> open(SyncBinding binding) =>
      GitWorker.open(_locationOf(binding), caBundle: caBundle);

  @override
  Future<void> discardNew(SyncBinding binding) async {
    final BindingsRead saved = await _bindings.load();
    if (saved.bindings.any(
      (SyncBinding b) => b.bindingId == binding.bindingId,
    )) {
      throw StateError("a saved binding's history is never discarded");
    }
    final Directory dir = Directory(_bindings.gitDirOf(binding.bindingId));
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
