import 'dart:async';

import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/sync_backend.dart';
import '../domain/sync_binding.dart';
import '../domain/sync_hooks.dart';
import '../domain/remote_access.dart';
import '../domain/sync_record.dart';
import '../domain/remote_transport.dart';
import '../domain/vault_identity.dart';
import 'conflict_state.dart';
import 'sync_enabler.dart';
import 'sync_safety.dart';
import 'vault_identity_store.dart';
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
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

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
  final StreamController<VaultId> _attached =
      StreamController<VaultId>.broadcast();

  /// Each vault whose sync starts, for views that show a vault's sync:
  /// set-up may start it from elsewhere, such as after a vault is created.
  Stream<VaultId> get attachedVaults => _attached.stream;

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
      now: _now,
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
    _attached.add(vault);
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

  SyncEnabler get _enabler => SyncEnabler(
    bindings: bindings,
    backends: backends,
    registered: vaults.vaults,
  );

  /// The vaults in this device's list.
  Future<List<VaultId>> registeredVaults() => vaults.vaults();

  /// Whether [vault] is opened and has no binding: sync can be set up on
  /// it (M7, slice 8).
  Future<bool> canSetUp(VaultId vault) async =>
      !_stopped &&
      _opened.containsKey(vault) &&
      !(await bindings.load()).bindings.any(
        (SyncBinding b) => b.vault == vault,
      );

  /// The opened [vault]'s sync identity, as `.plumo/vault.json` says.
  Future<IdentityRead> identityOf(VaultId vault) async {
    final ({SerializedVaultStorage storage, SyncHooks hooks})? opened =
        _opened[vault];
    if (opened == null) {
      throw StateError('the vault is not open');
    }
    return readVaultIdentity(opened.storage);
  }

  /// Whether the opened [vault] holds no file at all, hidden or not, synced
  /// or not: the only vault a download may go into (owner, 2026-11-29).
  /// Empty folders do not count.
  Future<bool> holdsNoFiles(VaultId vault) async {
    final ({SerializedVaultStorage storage, SyncHooks hooks})? opened =
        _opened[vault];
    if (opened == null) {
      throw StateError('the vault is not open');
    }
    Future<bool> walk(VaultStorage s, VaultPath folder) async {
      for (final VaultEntry e in await s.list(folder)) {
        if (!e.isDirectory || !await walk(s, e.path)) {
          return false;
        }
      }
      return true;
    }

    return opened.storage.barrier((VaultStorage s) => walk(s, VaultPath.root));
  }

  /// Sets up sync on the opened [vault] with a first upload to [url], then
  /// starts its sync (M7, slice 8).
  Future<EnableOutcome> setUpWithUpload(
    Vault vault, {
    required String url,
    HostedRemote? hosted,
    CredentialProvider credentials = const NoCredentials(),
    EnableProgress? onProgress,
  }) => _setUp(
    vault,
    (SerializedVaultStorage storage) => _enabler.enableWithUpload(
      vault: vault,
      storage: storage,
      remoteUrl: url,
      hosted: hosted,
      credentials: credentials,
      onProgress: onProgress,
    ),
  );

  /// Sets up sync on the opened [vault], an empty folder, with a first
  /// download of [vaultId] from [url], then starts its sync.
  Future<EnableOutcome> setUpWithDownload(
    Vault vault, {
    required StableVaultId vaultId,
    required String url,
    HostedRemote? hosted,
    CredentialProvider credentials = const NoCredentials(),
    EnableProgress? onProgress,
  }) => _setUp(
    vault,
    (SerializedVaultStorage storage) => _enabler.enableWithDownload(
      vault: vault,
      storage: storage,
      vaultId: vaultId,
      remoteUrl: url,
      hosted: hosted,
      credentials: credentials,
      onProgress: onProgress,
    ),
  );

  /// For the opened [vault], which already carries [vaultId] but whose
  /// binding was lost with this device's app data (M6, "Not in M6"):
  /// binds it to [url] with no history, starts its sync, and runs
  /// Reconnect sync without history (ADR-015, section 4).
  Future<SyncOutcome?> setUpWithReconnect(
    Vault vault, {
    required StableVaultId vaultId,
    required String url,
    HostedRemote? hosted,
  }) async {
    final ({SerializedVaultStorage storage, SyncHooks hooks})? opened =
        _opened[vault.id];
    if (opened == null || _stopped) {
      return null;
    }
    if ((await vaultsBoundToRemote(
      bindings,
      remoteKeyOf(hosted, url),
      registered: await vaults.vaults(),
    )).isNotEmpty) {
      // Never a second vault here on one remote (owner, 2026-11-29).
      return const SyncNotStarted(SyncStopReason.notReady);
    }
    await bindings.save(
      SyncBinding(
        bindingId: StableVaultId.generate().value,
        vault: vault.id,
        vaultId: vaultId,
        remoteUrl: url,
        hosted: hosted,
      ),
    );
    final VaultSync? sync = await attach(
      vault.id,
      opened.storage,
      opened.hooks,
    );
    return sync?.reconnect();
  }

  Future<EnableOutcome> _setUp(
    Vault vault,
    Future<EnableOutcome> Function(SerializedVaultStorage storage) enable,
  ) async {
    final ({SerializedVaultStorage storage, SyncHooks hooks})? opened =
        _opened[vault.id];
    if (opened == null || _stopped) {
      throw StateError('the vault is not open');
    }
    final EnableOutcome outcome = await enable(opened.storage);
    if (outcome is SyncEnabled) {
      if (outcome.published) {
        // Both sides hold the first revision now: said with its time, not
        // as "synced earlier" (found by the end-to-end suite, 2026-11-30).
        final DateTime at = _now().toUtc();
        try {
          await records.saveTimes(
            outcome.binding.bindingId,
            SyncTimes(syncedAt: at, checkedAt: at),
          );
        } on Object {
          // Only a hint for the status; never a setup failure.
        }
      }
      await attach(vault.id, opened.storage, opened.hooks);
    }
    return outcome;
  }

  /// Follows a repository that was renamed or transferred, after the user
  /// agreed (ADR-017, section 3: never silently): the binding's address
  /// becomes [diagnosis]'s new one. Nothing else changes. False when there
  /// is nothing to follow, or the new address is not one sync reaches.
  Future<bool> useMovedRemote(VaultId vault, RemoteDiagnosis diagnosis) async {
    final String? url = diagnosis.movedTo;
    if (url == null || _stopped) {
      return false;
    }
    final SyncBinding? b = (await bindings.load()).bindings
        .where((SyncBinding b) => b.vault == vault)
        .firstOrNull;
    if (b == null) {
      return false;
    }
    final HostedRemote? hosted = b.hosted;
    final SyncBinding moved = b.copyWith(
      remoteUrl: url,
      hosted: hosted == null
          ? null
          : HostedRemote(
              provider: hosted.provider,
              accountId: hosted.accountId,
              repositoryId: hosted.repositoryId,
              displayName: diagnosis.movedName ?? hosted.displayName,
            ),
    );
    if (!access.reaches(moved)) {
      return false;
    }
    final SyncBackend backend = await backends.open(moved);
    try {
      await backend.setRemote(url);
    } finally {
      await backend.close();
    }
    await bindings.save(moved);
    return true;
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

  /// Checks every synced vault for changes no sync has taken, such as edits
  /// made in another app while Plumo was in the background (F3).
  Future<void> checkLocalChanges() => Future.wait(<Future<void>>[
    for (final VaultSync s in _open.values) s.checkLocalChanges(),
  ]);

  /// Waits for every running step and stops sync, for a data-root move
  /// (ADR-016). A push that has started runs to its end.
  Future<void> stopAll() async {
    _stopped = true;
    unawaited(_attached.close());
    final List<VaultSync> all = _open.values.toList();
    _open.clear();
    for (final VaultSync s in all) {
      await s.close();
    }
  }
}
