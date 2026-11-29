/// Binding a vault to a sync history: the first upload, or the first
/// download into an empty folder (ADR-015, sections 1, 4, 6, and 7). In M6
/// only test fixtures and integration harnesses call it (M6, decision 1).
library;

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/commit_messages.dart';
import '../domain/history.dart';
import '../domain/remote_transport.dart';
import '../domain/sync_backend.dart';
import '../domain/sync_binding.dart';
import '../domain/sync_scope.dart';
import '../domain/sync_repository.dart';
import '../domain/vault_identity.dart';
import 'sync_safety.dart';
import 'vault_identity_store.dart';

/// Why a vault was not bound. Nothing in the vault changed, unless the
/// reason says so.
enum EnableRefusal {
  /// The vault's root holds `.git` (ADR-015, section 7).
  gitRepositoryInVault,

  /// `.plumo/vault.json` cannot be read; sync never guesses an identity.
  identityUnreadable,

  /// Upload: the remote already holds this vault's history.
  remoteHasHistory,

  /// Download: the remote holds no history for this vault.
  remoteHasNoHistory,

  /// Download: the remote's identity is another vault's.
  identityMismatch,

  /// Download: the folder holds files that are not the remote's.
  folderNotEmpty,

  /// The remote could not be reached; [EnableRefused.failure] says how.
  transport,

  /// Another vault on this device already syncs with this remote (owner,
  /// 2026-11-29); nothing was bound.
  remoteAlreadyBound,
}

sealed class EnableOutcome {
  const EnableOutcome();
}

final class SyncEnabled extends EnableOutcome {
  const SyncEnabled({
    required this.binding,
    required this.files,
    required this.nestedRepositories,
    this.push,
    this.published = true,
  });

  /// The binding as saved, after the push when there was one.
  final SyncBinding binding;

  /// How many files the first revision records.
  final int files;

  /// Folders inside the vault that hold their own `.git`: reported, not
  /// synced (ADR-015, section 7).
  final List<String> nestedRepositories;

  /// The first upload's push; null for a download.
  final PushOutcome? push;

  /// Whether the remote is confirmed to hold the first revision: the push
  /// succeeded, or an uncertain push was settled by a fetch (owner,
  /// 2026-11-29). Always true for a download. When false, the binding is
  /// kept and the next sync sends or settles it.
  final bool published;

  @override
  String toString() => 'SyncEnabled(${binding.bindingId}, $files files, $push)';
}

final class EnableRefused extends EnableOutcome {
  const EnableRefused(this.reason, {this.failure});

  final EnableRefusal reason;
  final TransportFailure? failure;

  @override
  String toString() =>
      'EnableRefused(${reason.name}${failure == null ? '' : ', $failure'})';
}

/// Progress of enabling: [done] of [total] files.
typedef EnableProgress = void Function(int done, int total);

final class SyncEnabler {
  SyncEnabler({
    required this.bindings,
    required this.backends,
    this.registered,
  });

  final SyncBindingStore bindings;
  final SyncBackends backends;

  /// The vaults in this device's list, for the one-remote rule; without
  /// it every binding counts.
  final Future<List<VaultId>> Function()? registered;

  static const String _anchor = 'enable';

  Future<bool> _boundElsewhere(HostedRemote? hosted, String url) async =>
      (await vaultsBoundToRemote(
        bindings,
        remoteKeyOf(hosted, url),
        registered: await registered?.call(),
      )).isNotEmpty;

  /// Binds [vault] and uploads its notes as the first revision of a new
  /// history at [remoteUrl]. The vault gets a stable identity unless it
  /// already has one (turning sync on again keeps it).
  Future<EnableOutcome> enableWithUpload({
    required Vault vault,
    required SerializedVaultStorage storage,
    required String remoteUrl,
    HostedRemote? hosted,
    CredentialProvider credentials = const NoCredentials(),
    EnableProgress? onProgress,
  }) async {
    final EnableRefusal? root = await _rootRefusal(storage);
    if (root != null) {
      return EnableRefused(root);
    }
    if (await _boundElsewhere(hosted, remoteUrl)) {
      return const EnableRefused(EnableRefusal.remoteAlreadyBound);
    }
    final IdentityRead identity = await readVaultIdentity(storage);
    final StableVaultId vaultId;
    switch (identity) {
      case IdentityUnreadable():
        return const EnableRefused(EnableRefusal.identityUnreadable);
      case IdentityFound(:final VaultIdentity identity):
        vaultId = identity.vaultId;
      case IdentityMissing():
        vaultId = StableVaultId.generate();
    }
    final SyncBinding binding = SyncBinding(
      bindingId: StableVaultId.generate().value,
      vault: vault.id,
      vaultId: vaultId,
      remoteUrl: remoteUrl,
      hosted: hosted,
    );
    final SyncBackend backend = await backends.create(binding);
    try {
      await backend.setRemote(remoteUrl);
      switch (await backend.fetch(binding.target, credentials: credentials)) {
        case Fetched(remote: null):
          break;
        case Fetched():
          await _discard(backend, binding);
          return const EnableRefused(EnableRefusal.remoteHasHistory);
        case FetchFailed(:final TransportFailure failure):
          await _discard(backend, binding);
          return EnableRefused(EnableRefusal.transport, failure: failure);
        case FetchCancelled():
          await _discard(backend, binding);
          return const EnableRefused(EnableRefusal.transport);
      }
      if (identity is IdentityMissing) {
        await writeVaultIdentity(storage, VaultIdentity(vaultId));
      }
      final List<String> paths = <String>[
        for (final WorkingChange c in await backend.changes())
          if (c.kind != WorkingChangeKind.deleted && isSyncedPath(c.path))
            c.path,
      ]..sort();
      await backend.stageInBatches(paths, onProgress: onProgress);
      final Revision first = await backend.prepareResult(
        paths: const <String>{},
        parents: const <Revision>[],
        anchor: _anchor,
        message: CommitMessages.enableSync,
      );
      if (!await backend.advance(binding.target, expected: null, next: first)) {
        throw StateError('the new history already had a target');
      }
      await backend.dropAnchor(_anchor);
      SyncBinding saved = binding.copyWith(firstRevision: first.id);
      await bindings.save(saved);

      final PushOutcome push = await backend.push(
        binding.target,
        credentials: credentials,
      );
      bool published = false;
      switch (push) {
        case PushSucceeded():
          saved = saved.copyWith(lastPushed: first.id);
          await bindings.save(saved);
          published = true;
        case PushUncertain():
          saved = saved.copyWith(
            uncertainPush: UncertainPush(expected: null, intended: first.id),
          );
          await bindings.save(saved);
          // Settled by a fetch at once, as a sync would (owner,
          // 2026-11-28): the remote at the first revision is success.
          // Anything else stays uncertain for the next sync to settle.
          final FetchOutcome check = await backend.fetch(
            binding.target,
            credentials: credentials,
          );
          if (check case Fetched(:final Revision? remote)
              when remote?.id == first.id) {
            saved = saved.copyWith(
              lastPushed: first.id,
              clearUncertainPush: true,
            );
            await bindings.save(saved);
            published = true;
          }
        case PushRefused() || PushNotStarted():
          break;
      }
      return SyncEnabled(
        binding: saved,
        files: paths.length,
        nestedRepositories: await _nestedRepositories(storage),
        push: push,
        published: published,
      );
    } finally {
      await backend.close();
    }
  }

  /// Binds [vault], an empty folder, to the history of [vaultId] at
  /// [remoteUrl], and writes that history's files into it through Plumo's
  /// storage. A folder that holds only some of those files, byte for byte
  /// (an interrupted download), is completed.
  Future<EnableOutcome> enableWithDownload({
    required Vault vault,
    required SerializedVaultStorage storage,
    required StableVaultId vaultId,
    required String remoteUrl,
    HostedRemote? hosted,
    CredentialProvider credentials = const NoCredentials(),
    EnableProgress? onProgress,
  }) async {
    final EnableRefusal? root = await _rootRefusal(storage);
    if (root != null) {
      return EnableRefused(root);
    }
    if (await _boundElsewhere(hosted, remoteUrl)) {
      return const EnableRefused(EnableRefusal.remoteAlreadyBound);
    }
    final SyncBinding binding = SyncBinding(
      bindingId: StableVaultId.generate().value,
      vault: vault.id,
      vaultId: vaultId,
      remoteUrl: remoteUrl,
      hosted: hosted,
    );
    final SyncBackend backend = await backends.create(binding);
    try {
      await backend.setRemote(remoteUrl);
      final Revision remote;
      switch (await backend.fetch(binding.target, credentials: credentials)) {
        case Fetched(remote: final Revision r?):
          remote = r;
        case Fetched():
          await _discard(backend, binding);
          return const EnableRefused(EnableRefusal.remoteHasNoHistory);
        case FetchFailed(:final TransportFailure failure):
          await _discard(backend, binding);
          return EnableRefused(EnableRefusal.transport, failure: failure);
        case FetchCancelled():
          await _discard(backend, binding);
          return const EnableRefused(EnableRefusal.transport);
      }
      final List<TreeFile> files = <TreeFile>[
        for (final TreeFile f in await backend.filesOf(remote))
          if (isSyncedPath(f.path)) f,
      ];
      final Map<String, Uint8List> bytes = <String, Uint8List>{
        for (final TreeFile f in files)
          f.path: await backend.content(f.content),
      };
      final Uint8List? identity = bytes[vaultIdentityPath];
      final IdentityRead read = identity == null
          ? const IdentityMissing()
          : decodeVaultIdentity(identity);
      if (read is! IdentityFound || read.identity.vaultId != vaultId) {
        await _discard(backend, binding);
        return const EnableRefused(EnableRefusal.identityMismatch);
      }

      // Write .plumo/ first (ADR-018's order: conflict data before the
      // files it describes), then the notes, in one exclusive step.
      final List<String> order = <String>[
        for (final TreeFile f in files)
          if (f.path.startsWith('.plumo/')) f.path,
        for (final TreeFile f in files)
          if (!f.path.startsWith('.plumo/')) f.path,
      ];
      final bool written = await storage.barrier((VaultStorage s) async {
        if (!await _holdsOnly(s, bytes)) {
          return false;
        }
        int done = 0;
        for (final String path in order) {
          final VaultPath at = VaultPath.parse(path);
          final VaultEntry? existing = await s.stat(at);
          if (existing == null) {
            await _ensureFolder(s, at.parent);
            await s.writeBytes(at, bytes[path]!);
          }
          onProgress?.call(++done, order.length);
        }
        return true;
      });
      if (!written) {
        await _discard(backend, binding);
        return const EnableRefused(EnableRefusal.folderNotEmpty);
      }

      if (!await backend.advance(
        binding.target,
        expected: null,
        next: remote,
      )) {
        throw StateError('the new history already had a target');
      }
      await backend.discardPrepared(order.toSet(), remote);
      final SyncBinding saved = binding.copyWith(
        firstRevision: remote.id,
        lastPushed: remote.id,
      );
      await bindings.save(saved);
      return SyncEnabled(
        binding: saved,
        files: order.length,
        nestedRepositories: await _nestedRepositories(storage),
      );
    } finally {
      await backend.close();
    }
  }

  Future<void> _discard(SyncBackend backend, SyncBinding binding) async {
    await backend.close();
    await backends.discardNew(binding);
  }

  static Future<EnableRefusal?> _rootRefusal(VaultStorage storage) async {
    await storage.checkAccess();
    if (await storage.stat(VaultPath.parse('.git')) != null) {
      return EnableRefusal.gitRepositoryInVault;
    }
    return null;
  }

  /// Whether every file in [s] is one of [expected], with its bytes.
  static Future<bool> _holdsOnly(
    VaultStorage s,
    Map<String, Uint8List> expected,
  ) async {
    final Map<String, Digest> hashes = <String, Digest>{
      for (final MapEntry<String, Uint8List> e in expected.entries)
        e.key: sha256.convert(e.value),
    };
    Future<bool> walk(VaultPath folder) async {
      for (final VaultEntry e in await s.list(folder)) {
        if (e.isDirectory) {
          if (!await walk(e.path)) {
            return false;
          }
          continue;
        }
        final Digest? want = hashes['${e.path}'];
        if (want == null || sha256.convert(await s.readBytes(e.path)) != want) {
          return false;
        }
      }
      return true;
    }

    return walk(VaultPath.root);
  }

  static Future<void> _ensureFolder(VaultStorage s, VaultPath folder) async {
    if (folder.isRoot || await s.stat(folder) != null) {
      return;
    }
    await _ensureFolder(s, folder.parent);
    await s.createDirectory(folder);
  }

  /// Folders below the root that hold their own `.git`, with `/`.
  static Future<List<String>> _nestedRepositories(VaultStorage s) async {
    final List<String> found = <String>[];
    Future<void> walk(VaultPath folder) async {
      for (final VaultEntry e in await s.list(folder)) {
        if (!e.isDirectory || e.path.name == '.git') {
          continue;
        }
        if (await s.stat(e.path.child('.git')) != null) {
          found.add('${e.path}');
          continue;
        }
        await walk(e.path);
      }
    }

    await walk(VaultPath.root);
    return found..sort();
  }
}
