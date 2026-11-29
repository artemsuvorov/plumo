/// GitHub as sync's discovery port (F5, owner, 2026-11-29): the private
/// repositories Plumo's installations reach, what each holds, and access
/// for the first transfer. Repository listing, creation, sign-in, and
/// installations stay here; sync sees only [RemoteLocation]s.
library;

import 'dart:typed_data';

import '../../sync/domain/remote_access.dart';
import '../../sync/domain/remote_directory.dart';
import '../../sync/domain/sync_account.dart';
import '../../sync/domain/sync_binding.dart';
import '../../sync/domain/vault_identity.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
import 'github_accounts.dart';
import 'github_remote_access.dart';

final class GitHubRemoteDirectory implements RemoteDirectory {
  GitHubRemoteDirectory({required this.accounts, required this.access});

  final GitHubAccounts accounts;
  final GitHubRemoteAccess access;

  static const String _vaultBranch = 'vaults/';

  @override
  String get providerName => 'GitHub';

  /// [repository] as a location of the connected account.
  Future<RemoteLocation> locationOf(GitHubRepository repository) async {
    final SyncAccount account = await _connected();
    return _location(account, repository);
  }

  static RemoteLocation _location(SyncAccount a, GitHubRepository r) =>
      RemoteLocation(
        hosted: HostedRemote(
          provider: githubProvider,
          accountId: a.id,
          repositoryId: r.id,
          displayName: r.fullName,
        ),
        url: r.cloneUrl,
        name: r.name,
      );

  @override
  Future<List<RemoteLocation>> locations() => _guard(() async {
    final SyncAccount account = await _connected();
    final Map<int, RemoteLocation> found = <int, RemoteLocation>{};
    for (final GitHubInstallation i in await accounts.installations()) {
      for (final GitHubRepository r in await accounts.repositoriesOf(i.id)) {
        // Only private repositories are ever offered (ADR-017, section 3).
        if (r.private) {
          found[r.id] = _location(account, r);
        }
      }
    }
    return found.values.toList()..sort((RemoteLocation a, RemoteLocation b) {
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
  });

  @override
  Future<RemoteContents> contentsOf(RemoteLocation location) =>
      _guard(() async {
        // Read again by its immutable ID: current name, still private.
        final GitHubRepository repo = await accounts.repository(
          location.hosted.repositoryId,
        );
        if (!repo.private) {
          return RemoteUnusable(
            '${repo.fullName} is public. Plumo syncs only with private '
            'repositories.',
          );
        }
        final List<String> branches = await accounts.vaultBranches(repo);
        if (branches.isEmpty) {
          return const RemoteHoldsNothing();
        }
        if (branches.length > 1) {
          return RemoteUnusable(
            '${repo.fullName} holds more than one vault. Choose a repository '
            'of its own for this vault.',
          );
        }
        final String branch = branches.single;
        final String remoteId = branch.substring(_vaultBranch.length);
        final Uint8List? bytes = await accounts.fileBytes(
          repo,
          vaultIdentityPath,
          ref: branch,
        );
        final IdentityRead remote = bytes == null
            ? const IdentityMissing()
            : decodeVaultIdentity(bytes);
        if (remote is! IdentityFound ||
            remote.identity.vaultId.value != remoteId) {
          return RemoteUnusable(
            '${repo.fullName} holds a vault whose identity cannot be read.',
          );
        }
        return RemoteHoldsVault(remote.identity.vaultId);
      });

  @override
  Future<RemoteAccessState> prepareFor(RemoteLocation location) =>
      access.prepareHosted(location.hosted, location.url);

  Future<SyncAccount> _connected() async {
    final SyncAccount? a = await accounts.account();
    if (a == null || !a.connected) {
      throw const RemoteDirectoryFailure(
        'Connect GitHub first.',
        reconnect: true,
      );
    }
    return a;
  }

  static Future<T> _guard<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on GitHubAccessFailure catch (e) {
      throw RemoteDirectoryFailure(e.message, reconnect: e.reconnect);
    } on GitHubFailure catch (e) {
      throw RemoteDirectoryFailure(describeGitHubFailure(e));
    }
  }
}

/// What a failed GitHub call means for the user.
String describeGitHubFailure(GitHubFailure e) => switch (e.kind) {
  GitHubFailureKind.offline => 'No network: GitHub could not be reached.',
  GitHubFailureKind.connection => 'The connection to GitHub failed.',
  GitHubFailureKind.tls => "GitHub's certificate was not trusted.",
  GitHubFailureKind.rateLimited =>
    'GitHub asked Plumo to wait. Try again later.',
  GitHubFailureKind.ssoRequired =>
    'This organization requires single sign-on. Sign in to it on GitHub, '
        'then try again.',
  GitHubFailureKind.forbidden =>
    'GitHub refused: Plumo may need updated permissions approved on GitHub.',
  GitHubFailureKind.notFound => 'Plumo cannot reach that repository any more.',
  _ => 'GitHub refused the request.',
};
