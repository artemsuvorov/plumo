/// GitHub remotes for sync (M7, slice 8; ADR-017, section 8): attaches
/// hosted bindings, and prepares their credentials before each transfer.
/// Hosted remotes are reached only where the hosted-transport gate allows
/// it (ADR-014, section 8); remotes on this device keep M6's rule.
library;

import '../../sync/domain/hosted_transport.dart';
import '../../sync/domain/remote_access.dart';
import '../../sync/domain/remote_scope.dart';
import '../../sync/domain/remote_transport.dart';
import '../../sync/domain/sync_account.dart';
import '../../sync/domain/sync_binding.dart';
import '../data/github_credential_provider.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
import 'github_accounts.dart';

/// Whether [url] is an HTTPS clone URL on [host], such as
/// `https://github.com/octocat/notes.git`, with no port, user info, query,
/// or fragment.
bool isGitHubCloneUrl(String url, {String host = 'github.com'}) {
  final Uri? u = Uri.tryParse(url);
  return u != null &&
      u.scheme == 'https' &&
      u.host == host &&
      !u.hasPort &&
      u.userInfo.isEmpty &&
      !u.hasQuery &&
      !u.hasFragment &&
      u.pathSegments.length == 2 &&
      u.pathSegments.every((String s) => s.isNotEmpty) &&
      u.pathSegments.last.endsWith('.git');
}

final class GitHubRemoteAccess implements RemoteAccess {
  GitHubRemoteAccess({required this.accounts, required this.hosted});

  final GitHubAccounts accounts;

  /// This process's gate (ADR-014, section 8).
  final HostedTransport hosted;

  static const LocalRemoteAccess _local = LocalRemoteAccess();
  static const String _name = 'GitHub';

  bool _isGitHub(SyncBinding b) => _isGitHubRemote(b.hosted, b.remoteUrl);

  bool _isGitHubRemote(HostedRemote? hosted, String? url) =>
      hosted?.provider == githubProvider &&
      url != null &&
      (accounts.endpoints.gitOnThisDevice
          ? isRemoteOnThisDevice(url)
          : isGitHubCloneUrl(url, host: accounts.endpoints.gitHost));

  @override
  bool reaches(SyncBinding binding) =>
      _local.reaches(binding) || _isGitHub(binding);

  @override
  Future<RemoteAccessState> prepare(
    SyncBinding binding, {
    bool force = false,
  }) async {
    if (_local.reaches(binding)) {
      return const RemoteAccessReady(NoCredentials());
    }
    return prepareHosted(binding.hosted, binding.remoteUrl, force: force);
  }

  /// Access to the GitHub repository of [remote] at [url], with or without
  /// a binding: before each transfer, and for setting sync up.
  Future<RemoteAccessState> prepareHosted(
    HostedRemote? remote,
    String? url, {
    bool force = false,
  }) async {
    if (!_isGitHubRemote(remote, url)) {
      return const RemoteAccessBlocked(
        RemoteAccessProblem.notConfigured,
        'This vault is synced with a remote Plumo does not reach.',
      );
    }
    final HostedTransport gate = hosted;
    if (gate is HostedTransportRefused) {
      return RemoteAccessBlocked(
        RemoteAccessProblem.hostedTransportOff,
        gate.reason,
        providerName: _name,
      );
    }
    if (!accounts.configured) {
      return const RemoteAccessBlocked(
        RemoteAccessProblem.notConfigured,
        'This build of Plumo has no GitHub configuration.',
        providerName: _name,
      );
    }
    final int accountId = remote!.accountId;
    final SyncAccount? account = await accounts.accountOf(accountId);
    if (account == null || !account.connected) {
      return RemoteAccessBlocked(
        RemoteAccessProblem.notConnected,
        'Connect GitHub as ${account?.login ?? 'the account this vault '
                'uses'} on this device to sync it.',
        providerName: _name,
      );
    }
    final GitHubCredentialProvider provider = accounts.providerFor(accountId);
    final CredentialPreparation p = await provider.prepare(force: force);
    switch (p) {
      case CredentialReady():
        return RemoteAccessReady(provider);
      case CredentialReconnectRequired(:final ReconnectReason reason):
        await accounts.markReconnect(accountId, reason);
        return RemoteAccessBlocked(
          RemoteAccessProblem.reconnectRequired,
          reconnectMessage(reason),
          providerName: _name,
        );
      case CredentialUnavailable(:final String message):
        return RemoteAccessBlocked(
          RemoteAccessProblem.unavailable,
          message,
          providerName: _name,
        );
    }
  }

  /// A Git refusal told apart through the REST API (ADR-017, section 8):
  /// Git's 403 and 404 carry no reason. The repository is looked up by its
  /// immutable ID, so a rename or a transfer is found, and never silently
  /// followed.
  @override
  Future<RemoteDiagnosis?> diagnose(
    SyncBinding binding,
    TransportFailure failure,
  ) async {
    final HostedRemote? remote = binding.hosted;
    if (remote == null || !_isGitHub(binding)) {
      return null;
    }
    final String name = remote.displayName;
    try {
      final GitHubRepository repo = await accounts.repository(
        remote.repositoryId,
      );
      if (repo.cloneUrl != binding.remoteUrl) {
        return RemoteDiagnosis(
          'The repository $name is now ${repo.fullName}. Use its new address '
          'to keep syncing; nothing else changes.',
          movedTo: repo.cloneUrl,
          movedName: repo.fullName,
        );
      }
      return RemoteDiagnosis(
        'GitHub refused access to $name. If Plumo asked for updated '
        "permissions, approve them in the installation's settings on "
        'GitHub. Your notes on this device are safe.',
      );
    } on GitHubAccessFailure catch (e) {
      return RemoteDiagnosis(e.message);
    } on GitHubFailure catch (e) {
      return switch (e.kind) {
        GitHubFailureKind.notFound => RemoteDiagnosis(
          "Plumo can no longer reach $name: it was removed from Plumo's "
          'repository access, Plumo was uninstalled from its account, or '
          'the repository was deleted. Your notes on this device are safe.',
        ),
        GitHubFailureKind.forbidden => RemoteDiagnosis(
          "GitHub refused access to $name. Approve Plumo's updated "
          "permissions in the installation's settings on GitHub.",
        ),
        GitHubFailureKind.ssoRequired => RemoteDiagnosis(
          "$name's organization requires single sign-on. Sign in to it on "
          'GitHub, then sync again.',
        ),
        _ => null,
      };
    }
  }
}
