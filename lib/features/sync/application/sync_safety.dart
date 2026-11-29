/// The checks that stand between a binding and any provider call, and the
/// flows that resolve what they find (ADR-015, sections 3, 3a, and 4).
/// Nothing here stages, records, or publishes anything.
library;

import '../../vaults/domain/vault.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/history.dart';
import '../domain/mass_deletion.dart';
import '../domain/sync_backend.dart';
import '../domain/sync_binding.dart';
import '../domain/sync_repository.dart';
import '../domain/sync_scope.dart';
import '../domain/vault_identity.dart';
import 'vault_identity_store.dart';

/// The vaults this device knows and their storage. Implemented over the
/// vault registry in the app, and by fixtures in tests.
abstract interface class VaultLocator {
  /// Every registered vault.
  Future<List<VaultId>> vaults();

  /// The storage of [vault], or null when it is not registered.
  VaultStorage? storageOf(VaultId vault);
}

/// The vaults whose bindings in [store], other than [except], sync with
/// the remote of [remoteKey]; empty for no remote. With [registered], only
/// vaults still in this device's list count: a vault removed from Plumo
/// keeps its binding (never deleted), but it cannot sync and is not
/// "another vault on this device" (owner, 2026-11-30).
Future<List<VaultId>> vaultsBoundToRemote(
  SyncBindingStore store,
  String? remoteKey, {
  String? except,
  Iterable<VaultId>? registered,
}) async {
  if (remoteKey == null) {
    return const <VaultId>[];
  }
  final Set<VaultId>? here = registered?.toSet();
  return <VaultId>[
    for (final SyncBinding b in (await store.load()).bindings)
      if (b.bindingId != except &&
          b.remoteKey == remoteKey &&
          (here == null || here.contains(b.vault)))
        b.vault,
  ];
}

/// Whether a binding may reach its provider now.
sealed class BindingReadiness {
  const BindingReadiness();
}

/// The folder is the synced vault, and no other folder claims its ID.
final class BindingReady extends BindingReadiness {
  const BindingReady();

  @override
  String toString() => 'BindingReady';
}

/// "Vault folder not found", or the vault is no longer registered. Offers
/// Relink; sync is off for the vault, and nothing is read as deleted.
final class BindingFolderMissing extends BindingReadiness {
  const BindingFolderMissing();

  @override
  String toString() => 'BindingFolderMissing';
}

/// "This folder is not the synced vault". Offers Relink.
final class BindingNotTheVault extends BindingReadiness {
  const BindingNotTheVault(this.found);
  final IdentityRead found;

  @override
  String toString() => 'BindingNotTheVault($found)';
}

/// Two or more registered folders carry the binding's vault ID (a copied
/// folder). Neither syncs until the user relinks or makes one independent.
final class BindingDuplicated extends BindingReadiness {
  const BindingDuplicated(this.vaults);

  /// Every registered vault that carries the ID, the bound one included.
  final List<VaultId> vaults;

  @override
  String toString() => 'BindingDuplicated($vaults)';
}

/// Another vault on this device syncs with the same remote (owner,
/// 2026-11-29). Neither syncs until one stops: nothing is replaced, and
/// the user can open the other vault.
final class BindingSharesRemote extends BindingReadiness {
  const BindingSharesRemote(this.vaults);

  /// The other registered vaults bound to the same remote.
  final List<VaultId> vaults;

  @override
  String toString() => 'BindingSharesRemote($vaults)';
}

/// Whether Relink is offered for a folder, and what it would mean.
sealed class RelinkCheck {
  const RelinkCheck();
}

/// Relink is not offered for the folder.
final class RelinkRefused extends RelinkCheck {
  const RelinkRefused(this.reason);
  final RelinkRefusal reason;

  @override
  String toString() => 'RelinkRefused(${reason.name})';
}

/// What Relink would attach, and what sync would then see (ADR-015,
/// section 3, step 4). Applied only by [SyncSafety.relink].
final class RelinkPreview extends RelinkCheck {
  const RelinkPreview({
    required this.binding,
    required this.candidate,
    required this.added,
    required this.changed,
    required this.missing,
    required this.massDeletion,
  });

  final SyncBinding binding;
  final VaultId candidate;

  /// Synced paths, against the binding's last revision.
  final List<String> added;
  final List<String> changed;
  final List<String> missing;

  /// Non-null when more than half of the tracked notes are missing: the
  /// user must confirm it explicitly (ADR-015, section 3).
  final MassDeletion? massDeletion;
}

/// Why Relink is not offered for a folder.
enum RelinkRefusal {
  /// The folder has no identity, or another vault's.
  notThisVault,

  /// Another binding already uses the folder.
  alreadyBound,

  /// Another registered folder carries the same ID.
  duplicated,

  /// The binding has no history to compare with yet.
  noHistory,

  /// Another vault on this device syncs with the binding's remote.
  remoteBoundElsewhere,
}

/// The state of a binding's local history (ADR-015, section 4).
sealed class HistoryState {
  const HistoryState();
}

final class HistoryIntact extends HistoryState {
  const HistoryIntact();

  @override
  String toString() => 'HistoryIntact';
}

/// "Sync history on this device was reset or replaced": a recorded
/// revision is missing or no longer an ancestor of the target. Only the
/// recovery flow runs.
final class HistoryReset extends HistoryState {
  const HistoryReset(this.reason);
  final String reason;

  @override
  String toString() => 'HistoryReset($reason)';
}

/// The history cannot be opened or read: its Git directory is set aside
/// (never deleted) before recovery.
final class HistoryCorrupt extends HistoryState {
  const HistoryCorrupt(this.reason);
  final String reason;

  @override
  String toString() => 'HistoryCorrupt($reason)';
}

final class SyncSafety {
  SyncSafety({
    required this.vaults,
    required this.bindings,
    required this.backends,
  });

  final VaultLocator vaults;
  final SyncBindingStore bindings;
  final SyncBackends backends;

  /// The ID each reachable registered vault carries; a vault without a
  /// readable identity is left out.
  Future<Map<VaultId, StableVaultId>> _identities() async {
    final Map<VaultId, StableVaultId> out = <VaultId, StableVaultId>{};
    for (final VaultId v in await vaults.vaults()) {
      final VaultStorage? s = vaults.storageOf(v);
      if (s == null) {
        continue;
      }
      try {
        if (await readVaultIdentity(s) case IdentityFound(:final identity)) {
          out[v] = identity.vaultId;
        }
      } on VaultUnavailable {
        continue;
      }
    }
    return out;
  }

  /// Every stable ID that two or more registered folders carry, with them.
  Future<Map<StableVaultId, List<VaultId>>> duplicates() async {
    final Map<StableVaultId, List<VaultId>> byId =
        <StableVaultId, List<VaultId>>{};
    (await _identities()).forEach((VaultId v, StableVaultId id) {
      (byId[id] ??= <VaultId>[]).add(v);
    });
    byId.removeWhere((_, List<VaultId> v) => v.length < 2);
    return byId;
  }

  /// The identity check and the duplicate check, before any provider call.
  Future<BindingReadiness> readiness(SyncBinding binding) async {
    final VaultStorage? storage = vaults.storageOf(binding.vault);
    if (storage == null) {
      return const BindingFolderMissing();
    }
    switch (await checkVaultIdentity(storage, binding.vaultId)) {
      case VaultFolderMissing():
        return const BindingFolderMissing();
      case NotTheSyncedVault(:final IdentityRead found):
        return BindingNotTheVault(found);
      case IdentityMatches():
        break;
    }
    final List<VaultId>? same = (await duplicates())[binding.vaultId];
    if (same != null) {
      return BindingDuplicated(same);
    }
    final List<VaultId> sharing = await vaultsBoundTo(
      binding.remoteKey,
      except: binding.bindingId,
    );
    if (sharing.isNotEmpty) {
      return BindingSharesRemote(sharing);
    }
    return const BindingReady();
  }

  /// The vaults on this device whose bindings, other than [except], sync
  /// with the remote of [remoteKey].
  Future<List<VaultId>> vaultsBoundTo(
    String? remoteKey, {
    String? except,
  }) async => vaultsBoundToRemote(
    bindings,
    remoteKey,
    except: except,
    registered: await vaults.vaults(),
  );

  /// Gives [vault]'s folder a new identity, so that it is a vault of its
  /// own: only `.plumo/vault.json` changes, and every other field in it is
  /// kept (ADR-015, section 3a). It is not synced until the user enables
  /// it. Returns the new ID.
  Future<StableVaultId> makeIndependent(VaultId vault) async {
    final VaultStorage storage = vaults.storageOf(vault)!;
    final IdentityRead read = await readVaultIdentity(storage);
    if (read is! IdentityFound) {
      throw StateError('only a folder with an identity is made independent');
    }
    if ((await bindings.load()).bindings.any(
      (SyncBinding b) => b.vault == vault,
    )) {
      throw StateError('a bound vault is relinked, not made independent');
    }
    final StableVaultId id = StableVaultId.generate();
    await writeVaultIdentity(storage, read.identity.withNewId(id));
    return id;
  }

  /// What attaching [candidate] to [binding] would mean, or why it is not
  /// offered. Reads only.
  Future<RelinkCheck> previewRelink(
    SyncBinding binding,
    VaultId candidate,
  ) async {
    final VaultStorage? storage = vaults.storageOf(candidate);
    if (storage == null ||
        await checkVaultIdentity(storage, binding.vaultId)
            is! IdentityMatches) {
      return const RelinkRefused(RelinkRefusal.notThisVault);
    }
    final List<SyncBinding> all = (await bindings.load()).bindings;
    if (all.any(
      (SyncBinding b) =>
          b.vault == candidate && b.bindingId != binding.bindingId,
    )) {
      return const RelinkRefused(RelinkRefusal.alreadyBound);
    }
    if ((await vaultsBoundTo(
      binding.remoteKey,
      except: binding.bindingId,
    )).isNotEmpty) {
      return const RelinkRefused(RelinkRefusal.remoteBoundElsewhere);
    }
    final List<VaultId> claiming = <VaultId>[
      for (final MapEntry<VaultId, StableVaultId> e
          in (await _identities()).entries)
        if (e.value == binding.vaultId && e.key != binding.vault) e.key,
    ];
    if (claiming.length > 1) {
      return const RelinkRefused(RelinkRefusal.duplicated);
    }
    final SyncBackend backend = await backends.open(
      binding.copyWith(vault: candidate),
    );
    try {
      final Revision? head = await backend.revisionOf(binding.target);
      if (head == null) {
        return const RelinkRefused(RelinkRefusal.noHistory);
      }
      final List<WorkingChange> changes = <WorkingChange>[
        for (final WorkingChange c in await backend.changes())
          if (isSyncedPath(c.path)) c,
      ];
      List<String> of(WorkingChangeKind k) => <String>[
        for (final WorkingChange c in changes)
          if (c.kind == k) c.path,
      ];
      final List<String> missing = of(WorkingChangeKind.deleted);
      return RelinkPreview(
        binding: binding,
        candidate: candidate,
        added: of(WorkingChangeKind.added),
        changed: of(WorkingChangeKind.modified),
        missing: missing,
        massDeletion: massDeletionOf(
          tracked: <String>[
            for (final TreeFile f in await backend.filesOf(head)) f.path,
          ],
          deleted: missing,
        ),
      );
    } finally {
      await backend.close();
    }
  }

  /// Attaches the previewed folder: one atomic write of the binding. The
  /// user confirmed [preview]; when it carries a mass deletion,
  /// [confirmedDeletion] must say so explicitly.
  Future<SyncBinding> relink(
    RelinkPreview preview, {
    bool confirmedDeletion = false,
  }) async {
    if (preview.massDeletion != null && !confirmedDeletion) {
      throw StateError('a mass deletion needs explicit confirmation');
    }
    final SyncBinding relinked = preview.binding.copyWith(
      vault: preview.candidate,
    );
    await bindings.save(relinked);
    return relinked;
  }

  /// Sets a corrupt history aside, never deleting it, and records that in
  /// the binding (ADR-015, section 4). Safe to repeat after a crash between
  /// the two.
  Future<SyncBinding> setAsideCorrupt(SyncBinding binding) async {
    final String name = await backends.setAside(binding);
    final SyncBinding saved = binding.copyWith(historySetAside: name);
    await bindings.save(saved);
    return saved;
  }

  /// Whether the binding's history is what it recorded (ADR-015,
  /// section 4): its first revision and its last pushed one must exist and
  /// be ancestors of the target. Run after the identity check.
  Future<HistoryState> history(SyncBinding binding) async {
    final SyncBackend backend;
    try {
      backend = await backends.open(binding);
    } on Object catch (error) {
      return HistoryCorrupt('the history does not open: $error');
    }
    try {
      try {
        await backend.changes();
      } on Object catch (error) {
        return HistoryCorrupt('the history cannot be read: $error');
      }
      final Revision? head = await backend.revisionOf(binding.target);
      for (final String? recorded in <String?>[
        binding.firstRevision,
        binding.lastPushed,
      ]) {
        if (recorded == null) {
          continue;
        }
        if (head == null) {
          return HistoryReset('the target is gone; $recorded was recorded');
        }
        final Revision r = Revision(recorded, DateTime.utc(1970));
        try {
          if (await backend.mergeBase(r, head) != r) {
            return HistoryReset('$recorded is not an ancestor of the target');
          }
        } on Object {
          return HistoryReset('$recorded is not in the history');
        }
      }
      return const HistoryIntact();
    } finally {
      await backend.close();
    }
  }
}
