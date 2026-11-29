import 'dart:async';

import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/sync_backend.dart';
import '../domain/sync_binding.dart';
import '../domain/sync_hooks.dart';
import '../domain/remote_access.dart';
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
    this.access = const LocalRemoteAccess(),
  });

  /// Which remotes sync attaches to, and the credentials of each transfer.
  /// Without an account provider, only repositories on this device (M6,
  /// owner, 2026-11-29); M7's provider adds hosted remotes through the
  /// hosted-transport gate.

  final SyncBindingStore bindings;
  final SyncRecordStore records;
  final SyncBackends backends;
  final VaultLocator vaults;
  final RemoteAccess access;

  bool _reachable(SyncBinding b) => access.reaches(b);

  late final SyncSafety safety = SyncSafety(
    vaults: vaults,
    bindings: bindings,
    backends: backends,
  );

  final Map<VaultId, VaultSync> _open = <VaultId, VaultSync>{};

  /// What each opened vault's sync runs over, bound or not, so that Relink
  /// can start sync on a vault that opened without a binding.
  final Map<VaultId, ({SerializedVaultStorage storage, SyncHooks hooks})>
  _opened = <VaultId, ({SerializedVaultStorage storage, SyncHooks hooks})>{};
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
    _opened[vault] = (storage: storage, hooks: hooks);
    final VaultSync? known = _open[vault];
    if (known != null) {
      return known;
    }
    await vaults.vaults(); // The registry as it is now.
    final BindingsRead read = await bindings.load();
    final SyncBinding? bound = read.bindings
        .where((SyncBinding b) => b.vault == vault)
        .firstOrNull;
    if (bound == null || !_reachable(bound)) {
      // Not bound, or bound to a remote M6 does not reach: no sync runs.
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
        access: access,
      ),
    );
    // Before anything else of this vault's sync; queued, so the vault
    // opens meanwhile.
    unawaited(sync.recover());
    return sync;
  }

  /// For an opened vault without a binding: Relink, when a binding of the
  /// same vault ID has lost its own folder (it is missing, or no longer
  /// that vault) and this folder can take its place (ADR-015, section 3).
  /// Reads only; null when Relink is not offered.
  Future<RelinkPreview?> relinkOffer(VaultId vault) async {
    if (_stopped || _open.containsKey(vault)) {
      return null;
    }
    await vaults.vaults();
    for (final SyncBinding b in (await bindings.load()).bindings) {
      if (b.vault == vault) {
        return null;
      }
      if (!_reachable(b)) {
        continue;
      }
      final BindingReadiness ready = await safety.readiness(b);
      if (ready is! BindingFolderMissing && ready is! BindingNotTheVault) {
        continue;
      }
      if (await safety.previewRelink(b, vault) case final RelinkPreview p) {
        return p;
      }
    }
    return null;
  }

  /// Attaches the previewed folder, which the user confirmed (with
  /// [confirmedDeletion] for a mass deletion), and starts its sync.
  Future<VaultSync?> relink(
    RelinkPreview preview, {
    bool confirmedDeletion = false,
  }) async {
    await safety.relink(preview, confirmedDeletion: confirmedDeletion);
    await _open.remove(preview.binding.vault)?.close();
    final ({SerializedVaultStorage storage, SyncHooks hooks})? opened =
        _opened[preview.candidate];
    return opened == null
        ? null
        : attach(preview.candidate, opened.storage, opened.hooks);
  }

  /// Gives [vault]'s folder a new identity, so that it is a vault of its
  /// own and no longer a duplicate (ADR-015, section 3a).
  Future<void> makeIndependent(VaultId vault) async {
    await vaults.vaults();
    await safety.makeIndependent(vault);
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
