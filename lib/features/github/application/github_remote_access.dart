/// GitHub remotes for sync (M7, slice 8; ADR-017, section 8): attaches
/// hosted bindings, and prepares their credentials before each transfer.
/// Hosted remotes are reached only where the hosted-transport gate allows
/// it (ADR-014, section 8); remotes on this device keep M6's rule.
library;

import '../../sync/domain/hosted_transport.dart';
import '../../sync/domain/remote_access.dart';
import '../../sync/domain/remote_transport.dart';
import '../../sync/domain/sync_account.dart';
import '../../sync/domain/sync_binding.dart';
import '../data/github_credential_provider.dart';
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

  bool _isGitHub(SyncBinding b) {
    final String? url = b.remoteUrl;
    return b.hosted?.provider == githubProvider &&
        url != null &&
        isGitHubCloneUrl(url, host: accounts.endpoints.gitHost);
  }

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
    if (!_isGitHub(binding)) {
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
      );
    }
    if (!accounts.configured) {
      return const RemoteAccessBlocked(
        RemoteAccessProblem.notConfigured,
        'This build of Plumo has no GitHub configuration.',
      );
    }
    final int accountId = binding.hosted!.accountId;
    final SyncAccount? account = await accounts.accountOf(accountId);
    if (account == null || !account.connected) {
      return RemoteAccessBlocked(
        RemoteAccessProblem.notConnected,
        'Connect GitHub as ${account?.login ?? 'the account this vault '
                'uses'} on this device to sync it.',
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
        );
      case CredentialUnavailable(:final String message):
        return RemoteAccessBlocked(RemoteAccessProblem.unavailable, message);
    }
  }
}
