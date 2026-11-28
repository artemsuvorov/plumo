import 'dart:async';

import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/sync_backend.dart';
import '../domain/sync_binding.dart';
import '../domain/sync_hooks.dart';
import '../domain/sync_record.dart';
import 'conflict_state.dart';
import 'sync_safety.dart';
import 'sync_step.dart';
import 'vault_sync.dart';

/// Sync for the app's vaults on this device: a [VaultSync] for each
/// opened vault that is bound, over the same serialized storage as its
/// notes, so every sync write queues with the app's own (doc 18).
final class SyncServices {
  SyncServices({
    required this.bindings,
    required this.records,
    required this.backends,
    required this.vaults,
  });

  final SyncBindingStore bindings;
  final SyncRecordStore records;
  final SyncBackends backends;
  final VaultLocator vaults;

  late final SyncSafety safety = SyncSafety(
    vaults: vaults,
    bindings: bindings,
    backends: backends,
  );

  final Map<VaultId, VaultSync> _open = <VaultId, VaultSync>{};
  bool _stopped = false;

  /// The sync of [vault] once [attach] found it bound; null otherwise.
  VaultSync? of(VaultId vault) => _open[vault];

  /// Called when [vault] opens: when it is bound on this device, starts its
  /// sync over [storage] and [hooks], runs startup recovery first (doc 18,
  /// "Recovery"), and returns it. Null for a vault that is not bound.
  Future<VaultSync?> attach(
    VaultId vault,
    SerializedVaultStorage storage,
    SyncHooks hooks,
  ) async {
    if (_stopped) {
      return null;
    }
    final VaultSync? known = _open[vault];
    if (known != null) {
      return known;
    }
    await vaults.vaults(); // The registry as it is now.
    final BindingsRead read = await bindings.load();
    if (!read.bindings.any((SyncBinding b) => b.vault == vault)) {
      return null;
    }
    final VaultSync sync = _open[vault] = VaultSync(
      vault: vault,
      bindings: bindings,
      records: records,
      storage: storage,
      hooks: hooks,
      step: () => SyncStep(
        bindings: bindings,
        records: records,
        backends: backends,
        safety: safety,
        storage: storage,
        hooks: hooks,
      ),
    );
    // Before anything else of this vault's sync; queued, so the vault
    // opens meanwhile.
    unawaited(sync.recover());
    return sync;
  }

  /// Why [path] of [storage]'s vault may not be renamed, moved, or deleted
  /// now: the files of an unresolved conflict and the folders holding them
  /// (ADR-018, section 6). For every vault, bound or not, since conflict
  /// data may have arrived in a copied folder.
  static Future<String?> relocationReason(
    SerializedVaultStorage storage,
    VaultPath path,
  ) async => (await readConflictState(storage)).relocationBlocked(path);

  /// Waits for every running step and stops sync, for a data-root move
  /// (ADR-016). A push that has started runs to its end.
  Future<void> stopAll() async {
    _stopped = true;
    final List<VaultSync> all = _open.values.toList();
    _open.clear();
    for (final VaultSync s in all) {
      await s.close();
    }
  }
}
