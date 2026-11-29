/// Setting up sync with GitHub on an opened vault (M7, slice 8): the first
/// user entry point. One private repository per vault (owner, 2026-11-29).
///
/// What happens follows from the vault and the repository, and is shown
/// to the user before anything runs:
/// - the repository holds no vault: upload this vault to it;
/// - it holds this vault's ID: this device lost its sync data, so
///   Reconnect sync without history runs (ADR-015, section 4);
/// - it holds another vault and this vault is empty: download it here;
/// - it holds another vault and this one holds any file, or more than one
///   vault: refused, nothing changes.
library;

import 'dart:typed_data';

import '../../sync/application/sync_enabler.dart';
import '../../sync/application/sync_services.dart';
import '../../sync/application/sync_step.dart';
import '../../sync/domain/remote_transport.dart';
import '../../sync/domain/sync_binding.dart';
import '../../sync/domain/vault_identity.dart';
import '../../vaults/domain/vault.dart';
import '../data/github_credential_provider.dart';
import '../domain/github_models.dart';
import 'github_accounts.dart';

sealed class SetupPlan {
  const SetupPlan(this.repository);

  final GitHubRepository repository;
}

final class SetupUpload extends SetupPlan {
  const SetupUpload(super.repository);
}

final class SetupDownload extends SetupPlan {
  const SetupDownload(super.repository, this.vaultId);

  final StableVaultId vaultId;
}

final class SetupReconnect extends SetupPlan {
  const SetupReconnect(super.repository, this.vaultId);

  final StableVaultId vaultId;
}

final class SetupRefused extends SetupPlan {
  const SetupRefused(super.repository, this.reason);

  final String reason;
}

sealed class SetupResult {
  const SetupResult();
}

final class SetupDone extends SetupResult {
  const SetupDone({this.files, this.reconnect});

  /// Files the first upload or download recorded.
  final int? files;

  /// The outcome of Reconnect sync without history.
  final SyncOutcome? reconnect;
}

/// Sync is set up on this device, but GitHub is not confirmed to hold the
/// vault yet (owner, 2026-11-29): never reported as success. The next sync
/// sends or settles it.
final class SetupNotPublished extends SetupResult {
  const SetupNotPublished(this.message);

  final String message;
}

final class SetupFailed extends SetupResult {
  const SetupFailed(this.message, {this.reconnect = false});

  final String message;

  /// GitHub must be connected again first.
  final bool reconnect;
}

final class GitHubVaultSetup {
  GitHubVaultSetup({required this.accounts, required this.sync});

  final GitHubAccounts accounts;
  final SyncServices sync;

  /// What setting up [vault] with [repository] would do. Reads only.
  Future<SetupPlan> plan(VaultId vault, GitHubRepository repository) async {
    if (!repository.private) {
      return SetupRefused(
        repository,
        '${repository.fullName} is public. Plumo syncs only with private '
        'repositories.',
      );
    }
    final List<String> branches = await accounts.vaultBranches(repository);
    final IdentityRead local = await sync.identityOf(vault);
    if (local is IdentityUnreadable) {
      return SetupRefused(
        repository,
        "This vault's sync identity (.plumo/vault.json) cannot be read.",
      );
    }
    final StableVaultId? localId = local is IdentityFound
        ? local.identity.vaultId
        : null;
    if (branches.isEmpty) {
      return SetupUpload(repository);
    }
    if (branches.length > 1) {
      return SetupRefused(
        repository,
        '${repository.fullName} holds more than one vault. Choose a '
        'repository of its own for this vault.',
      );
    }
    final String branch = branches.single;
    final String remoteId = branch.substring('vaults/'.length);
    if (localId != null && localId.value == remoteId) {
      return SetupReconnect(repository, localId);
    }
    final Uint8List? bytes = await accounts.fileBytes(
      repository,
      vaultIdentityPath,
      ref: branch,
    );
    final IdentityRead remote = bytes == null
        ? const IdentityMissing()
        : decodeVaultIdentity(bytes);
    if (remote is! IdentityFound || remote.identity.vaultId.value != remoteId) {
      return SetupRefused(
        repository,
        '${repository.fullName} holds a vault whose identity cannot be '
        'read.',
      );
    }
    if (localId != null || !await sync.holdsNoFiles(vault)) {
      // Never downloaded into a vault that holds anything (owner,
      // 2026-11-29): nothing here is overwritten or mixed in.
      return SetupRefused(
        repository,
        '${repository.fullName} holds another vault, and this vault is not '
        'empty. Plumo downloads only into an empty vault: add that vault '
        'to Plumo as a new vault instead.',
      );
    }
    return SetupDownload(repository, remote.identity.vaultId);
  }

  /// Runs [plan] on [vault]. Nothing is published before the plan was
  /// shown; refusals change nothing.
  Future<SetupResult> run(
    Vault vault,
    SetupPlan plan, {
    EnableProgress? onProgress,
  }) async {
    final SyncAccountRef? account = await _account();
    if (account == null) {
      return const SetupFailed('Connect GitHub first.', reconnect: true);
    }
    final GitHubRepository repo = plan.repository;
    final HostedRemote hosted = HostedRemote(
      provider: githubProvider,
      accountId: account.id,
      repositoryId: repo.id,
      displayName: repo.fullName,
    );
    final GitHubCredentialProvider provider = accounts.providerFor(account.id);
    switch (await provider.prepare()) {
      case CredentialReconnectRequired(:final ReconnectReason reason):
        await accounts.markReconnect(account.id, reason);
        return SetupFailed(reconnectMessage(reason), reconnect: true);
      case CredentialUnavailable(:final String message):
        return SetupFailed(message);
      case CredentialReady():
        break;
    }
    switch (plan) {
      case SetupRefused(:final String reason):
        return SetupFailed(reason);
      case SetupUpload():
        return _enabled(
          await sync.setUpWithUpload(
            vault,
            url: repo.cloneUrl,
            hosted: hosted,
            credentials: provider,
            onProgress: onProgress,
          ),
        );
      case SetupDownload(:final StableVaultId vaultId):
        return _enabled(
          await sync.setUpWithDownload(
            vault,
            vaultId: vaultId,
            url: repo.cloneUrl,
            hosted: hosted,
            credentials: provider,
            onProgress: onProgress,
          ),
        );
      case SetupReconnect(:final StableVaultId vaultId):
        final SyncOutcome? o = await sync.setUpWithReconnect(
          vault,
          vaultId: vaultId,
          url: repo.cloneUrl,
          hosted: hosted,
        );
        return o == null
            ? const SetupFailed('The vault is no longer open.')
            : SetupDone(reconnect: o);
    }
  }

  Future<SyncAccountRef?> _account() async {
    final account = await accounts.account();
    return account == null || !account.connected
        ? null
        : SyncAccountRef(account.id);
  }

  static SetupResult _enabled(EnableOutcome o) => switch (o) {
    SyncEnabled(published: true, :final int files) => SetupDone(files: files),
    SyncEnabled(:final PushOutcome? push) => SetupNotPublished(switch (push) {
      PushRefused(:final String reason) =>
        'GitHub refused the first upload ($reason). Your notes are safe '
            'on this device; sync again to send them.',
      PushNotStarted(:final TransportFailure? failure) =>
        'The first upload could not start${failure == null ? '' : ': ${failure.message}'}. '
            'Your notes are safe on this device; sync again to send them.',
      _ =>
        'It is not certain that your notes reached GitHub. The next sync '
            'checks and sends them.',
    }),
    EnableRefused(:final EnableRefusal reason, :final failure) => SetupFailed(
      switch (reason) {
        EnableRefusal.gitRepositoryInVault =>
          'This vault folder holds a Git repository (.git), so Plumo does '
              'not sync it.',
        EnableRefusal.identityUnreadable =>
          "This vault's sync identity (.plumo/vault.json) cannot be read.",
        EnableRefusal.remoteHasHistory =>
          'The repository already holds this vault. Nothing was changed.',
        EnableRefusal.remoteHasNoHistory =>
          'The repository holds no vault yet. Nothing was changed.',
        EnableRefusal.identityMismatch =>
          'The repository holds a different vault than it says. Nothing '
              'was changed.',
        EnableRefusal.folderNotEmpty =>
          'This vault is not empty. Download into a new, empty vault.',
        EnableRefusal.transport =>
          'GitHub could not be reached${failure == null ? '' : ': ${failure.message}'}. '
              'Nothing was changed.',
      },
    ),
  };
}

final class SyncAccountRef {
  const SyncAccountRef(this.id);

  final int id;
}
