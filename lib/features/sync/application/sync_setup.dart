/// Setting up sync on an opened vault with a remote location (M7, slice 8;
/// provider-neutral since F5, owner, 2026-11-29). What happens follows from
/// the vault and what the location holds, and is shown to the user before
/// anything runs:
/// - the location holds no vault: upload this vault to it;
/// - it holds this vault's ID: this device lost its sync data, so
///   Reconnect sync without history runs (ADR-015, section 4);
/// - it holds another vault and this vault holds no file at all: download
///   it here (owner, 2026-11-29: never into a vault that holds anything);
/// - otherwise refused, and nothing changes.
library;

import '../../vaults/domain/vault.dart';
import '../domain/remote_access.dart';
import '../domain/remote_directory.dart';
import '../domain/remote_transport.dart';
import '../domain/sync_binding.dart';
import '../domain/vault_identity.dart';
import 'sync_enabler.dart';
import 'sync_safety.dart';
import 'sync_services.dart';
import 'sync_step.dart';

sealed class SetupPlan {
  const SetupPlan(this.location);

  final RemoteLocation location;
}

final class SetupUpload extends SetupPlan {
  const SetupUpload(super.location);
}

final class SetupDownload extends SetupPlan {
  const SetupDownload(super.location, this.vaultId);

  final StableVaultId vaultId;
}

final class SetupReconnect extends SetupPlan {
  const SetupReconnect(super.location, this.vaultId);

  final StableVaultId vaultId;
}

/// Another vault on this device already syncs with the location (owner,
/// 2026-11-29): nothing is bound; the user can open [vault] instead.
final class SetupAlreadyHere extends SetupPlan {
  const SetupAlreadyHere(super.location, this.vault);

  final VaultId vault;
}

final class SetupRefused extends SetupPlan {
  const SetupRefused(super.location, this.reason);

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

/// Sync is set up on this device, but the remote is not confirmed to hold
/// the vault yet (owner, 2026-11-29): never reported as success. The next
/// sync sends or settles it.
final class SetupNotPublished extends SetupResult {
  const SetupNotPublished(this.message);

  final String message;
}

final class SetupFailed extends SetupResult {
  const SetupFailed(this.message, {this.reconnect = false});

  final String message;

  /// The account must be connected again first.
  final bool reconnect;
}

/// What a refusal says when another vault here syncs with the place.
const String alreadyHereMessage =
    'Another vault on this device already syncs with that place. Nothing '
    'was changed.';

final class SyncSetup {
  SyncSetup({required this.sync, required this.directory});

  final SyncServices sync;
  final RemoteDirectory directory;

  String get _provider => directory.providerName;

  /// What setting up [vault] with [location] would do. Reads only.
  /// Failures to read the location are [RemoteDirectoryFailure].
  Future<SetupPlan> plan(VaultId vault, RemoteLocation location) async {
    // By the location's stable identity, before the provider is asked.
    final List<VaultId> here = await vaultsBoundToRemote(
      sync.bindings,
      remoteKeyOf(location.hosted, location.url),
    );
    if (here.where((VaultId v) => v != vault).firstOrNull
        case final VaultId other) {
      if ((await sync.registeredVaults()).contains(other)) {
        return SetupAlreadyHere(location, other);
      }
      // Its vault was removed from Plumo and keeps its binding: only
      // getting it again, which reopens its folder, may use this place.
      return SetupRefused(
        location,
        '${location.displayName} is synced with a vault that was removed '
        'from Plumo on this device. Get that vault from GitHub again to '
        'reopen its folder; no other vault here may sync with it.',
      );
    }
    final RemoteContents contents = await directory.contentsOf(location);
    final IdentityRead local = await sync.identityOf(vault);
    if (local is IdentityUnreadable) {
      return SetupRefused(
        location,
        "This vault's sync identity (.plumo/vault.json) cannot be read.",
      );
    }
    final StableVaultId? localId = local is IdentityFound
        ? local.identity.vaultId
        : null;
    switch (contents) {
      case RemoteUnusable(:final String reason):
        return SetupRefused(location, reason);
      case RemoteHoldsNothing():
        return SetupUpload(location);
      case RemoteHoldsVault(:final StableVaultId vaultId)
          when vaultId == localId:
        return SetupReconnect(location, vaultId);
      case RemoteHoldsVault(:final StableVaultId vaultId):
        if (localId != null || !await sync.holdsNoFiles(vault)) {
          // Never downloaded into a vault that holds anything: nothing
          // here is overwritten or mixed in.
          return SetupRefused(
            location,
            '${location.displayName} holds another vault, and this vault '
            'is not empty. Plumo downloads only into an empty vault: add '
            'that vault to Plumo as a new vault instead.',
          );
        }
        return SetupDownload(location, vaultId);
    }
  }

  /// Runs [plan] on [vault]. Nothing is published before the plan was
  /// shown; refusals change nothing.
  Future<SetupResult> run(
    Vault vault,
    SetupPlan plan, {
    EnableProgress? onProgress,
  }) async {
    if (plan case SetupRefused(:final String reason)) {
      return SetupFailed(reason);
    }
    if (plan is SetupAlreadyHere) {
      return const SetupFailed(alreadyHereMessage);
    }
    final RemoteLocation where = plan.location;
    final CredentialProvider credentials;
    switch (await directory.prepareFor(where)) {
      case RemoteAccessBlocked(
        :final RemoteAccessProblem problem,
        :final String message,
      ):
        return SetupFailed(
          message,
          reconnect:
              problem == RemoteAccessProblem.notConnected ||
              problem == RemoteAccessProblem.reconnectRequired,
        );
      case RemoteAccessReady(credentials: final CredentialProvider c):
        credentials = c;
    }
    switch (plan) {
      case SetupRefused(:final String reason):
        return SetupFailed(reason);
      case SetupAlreadyHere():
        return const SetupFailed(alreadyHereMessage);
      case SetupUpload():
        return _enabled(
          await sync.setUpWithUpload(
            vault,
            url: where.url,
            hosted: where.hosted,
            credentials: credentials,
            onProgress: onProgress,
          ),
        );
      case SetupDownload(:final StableVaultId vaultId):
        return _enabled(
          await sync.setUpWithDownload(
            vault,
            vaultId: vaultId,
            url: where.url,
            hosted: where.hosted,
            credentials: credentials,
            onProgress: onProgress,
          ),
        );
      case SetupReconnect(:final StableVaultId vaultId):
        final SyncOutcome? o = await sync.setUpWithReconnect(
          vault,
          vaultId: vaultId,
          url: where.url,
          hosted: where.hosted,
        );
        return o == null
            ? const SetupFailed('The vault is no longer open.')
            : SetupDone(reconnect: o);
    }
  }

  SetupResult _enabled(EnableOutcome o) => switch (o) {
    SyncEnabled(published: true, :final int files) => SetupDone(files: files),
    SyncEnabled(:final PushOutcome? push) => SetupNotPublished(switch (push) {
      PushRefused(:final String reason) =>
        '$_provider refused the first upload ($reason). Your notes are '
            'safe on this device; sync again to send them.',
      PushNotStarted(:final TransportFailure? failure) =>
        'The first upload could not start'
            '${failure == null ? '' : ': ${failure.message}'}. Your notes '
            'are safe on this device; sync again to send them.',
      _ =>
        'It is not certain that your notes reached $_provider. The next '
            'sync checks and sends them.',
    }),
    EnableRefused(:final EnableRefusal reason, :final failure) => SetupFailed(
      switch (reason) {
        EnableRefusal.gitRepositoryInVault =>
          'This vault folder holds a Git repository (.git), so Plumo does '
              'not sync it.',
        EnableRefusal.identityUnreadable =>
          "This vault's sync identity (.plumo/vault.json) cannot be read.",
        EnableRefusal.remoteHasHistory =>
          'That place already holds this vault. Nothing was changed.',
        EnableRefusal.remoteHasNoHistory =>
          'That place holds no vault yet. Nothing was changed.',
        EnableRefusal.identityMismatch =>
          'That place holds a different vault than it says. Nothing was '
              'changed.',
        EnableRefusal.folderNotEmpty =>
          'This vault is not empty. Plumo downloads only into an empty '
              'vault.',
        EnableRefusal.remoteAlreadyBound => alreadyHereMessage,
        EnableRefusal.transport =>
          '$_provider could not be reached'
              '${failure == null ? '' : ': ${failure.message}'}. Nothing '
              'was changed.',
      },
    ),
  };
}
