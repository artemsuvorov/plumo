/// GitHub accounts on this device (M7, slices 6 and 7; ADR-017, sections 2,
/// 3, 6, and 7): connecting through the device flow, the account's state,
/// Disconnect on this device, and the REST calls made with its token. One
/// connected account per device in M7 (owner, 2026-11-29); accounts are
/// keyed by their numeric GitHub user ID, so more can come later.
library;

import 'dart:async';
import 'dart:typed_data';

import '../../sync/domain/sync_account.dart';
import '../data/account_lock.dart';
import '../data/github_api.dart';
import '../data/github_credential_provider.dart';
import '../data/github_http.dart';
import '../data/github_oauth.dart';
import '../domain/credential_store.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
import 'device_authorization.dart';

const String githubProvider = 'github';

/// The account as the UI shows it.
sealed class GitHubAccountState {
  const GitHubAccountState();
}

/// The build has no GitHub App configuration.
final class GitHubNotConfigured extends GitHubAccountState {
  const GitHubNotConfigured();
}

/// No GitHub account on this device.
final class GitHubNoAccount extends GitHubAccountState {
  const GitHubNoAccount();
}

final class GitHubConnected extends GitHubAccountState {
  const GitHubConnected(this.user);

  final GitHubUser user;
}

/// A credential was expected and is not usable: the device flow again,
/// for the same user, resumes sync without re-linking (ADR-017, section 6).
final class GitHubReconnectRequired extends GitHubAccountState {
  const GitHubReconnectRequired(this.user, this.reason);

  final GitHubUser user;
  final ReconnectReason reason;
}

/// Known, but disconnected on this device, or connected on another device
/// whose data root this is.
final class GitHubNotConnected extends GitHubAccountState {
  const GitHubNotConnected(this.user);

  final GitHubUser user;
}

/// A call that needed a token could not run.
final class GitHubAccessFailure implements Exception {
  const GitHubAccessFailure(this.message, {this.reconnect = false});

  final String message;

  /// The account must be connected again.
  final bool reconnect;

  @override
  String toString() => 'GitHubAccessFailure($message)';
}

final class GitHubAccounts {
  GitHubAccounts({
    required this.app,
    required this.store,
    required this.credentials,
    required this.http,
    AccountLock? lock,
    GitHubEndpoints? endpoints,
    DateTime Function()? now,
  }) : endpoints = endpoints ?? GitHubEndpoints.github,
       lock = lock ?? FileAccountLock(),
       _now = now ?? DateTime.now;

  /// Null when the build has no GitHub App configuration.
  final GitHubAppConfig? app;
  final SyncAccountStore store;
  final GitHubCredentials credentials;
  final GitHubHttp http;
  final AccountLock lock;
  final GitHubEndpoints endpoints;
  final DateTime Function() _now;

  late final GitHubApi api = GitHubApi(http, endpoints: endpoints);
  final Map<int, GitHubCredentialProvider> _providers =
      <int, GitHubCredentialProvider>{};
  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// Fires after the account's state may have changed.
  Stream<void> get changes => _changes.stream;

  bool get configured => app != null;

  GitHubOAuth get _oauth =>
      GitHubOAuth(http, app: app!, endpoints: endpoints, now: _now);

  Future<List<SyncAccount>> _accounts() async => <SyncAccount>[
    for (final SyncAccount a in await store.load())
      if (a.provider == githubProvider) a,
  ];

  /// The account of this device, connected or not; null when none.
  Future<SyncAccount?> account() async {
    final List<SyncAccount> all = await _accounts();
    return all.where((SyncAccount a) => a.connected).firstOrNull ??
        all.firstOrNull;
  }

  Future<SyncAccount?> accountOf(int userId) async =>
      (await _accounts()).where((SyncAccount a) => a.id == userId).firstOrNull;

  /// The state of the device's account, checking its credential.
  Future<GitHubAccountState> state() async {
    if (!configured) {
      return const GitHubNotConfigured();
    }
    final SyncAccount? a = await account();
    if (a == null) {
      return const GitHubNoAccount();
    }
    final GitHubUser user = GitHubUser(id: a.id, login: a.login);
    if (!a.connected) {
      return GitHubNotConnected(user);
    }
    if (a.reconnectReason != null) {
      return GitHubReconnectRequired(user, _reasonOf(a.reconnectReason));
    }
    final CredentialRead read = await credentials.load(a.id);
    return switch (read) {
      CredentialFound() => GitHubConnected(user),
      CredentialMissing(:final bool unreadable) => GitHubReconnectRequired(
        user,
        unreadable ? ReconnectReason.unreadable : ReconnectReason.noCredential,
      ),
      // Not known to be broken: shown as connected; a sync says more.
      CredentialStoreUnavailable() => GitHubConnected(user),
    };
  }

  static ReconnectReason _reasonOf(String? name) =>
      ReconnectReason.values
          .where((ReconnectReason r) => r.name == name)
          .firstOrNull ??
      ReconnectReason.rejected;

  /// A new device-flow attempt; only after the user pressed Connect.
  DeviceAuthorization startConnect() {
    if (!configured) {
      throw StateError('GitHub is not configured in this build');
    }
    return DeviceAuthorization(oauth: _oauth, api: api, now: _now);
  }

  /// Keeps an approval the user confirmed as their account: the whole
  /// token pair in secure storage, then the account reference. Throws
  /// [SecureStoreFailure] when secure storage cannot be used; nothing is
  /// then kept anywhere else.
  Future<void> confirm(DeviceAuthorized authorized) async {
    final GitHubUser user = authorized.user;
    final RefreshMarker? marker = await credentials.marker(user.id);
    final CredentialRead previous = await credentials.load(user.id);
    final int generation = switch (previous) {
      CredentialFound(:final GitHubCredentialRecord record) =>
        record.generation + 1,
      _ => (marker?.generation ?? 0) + 1,
    };
    await credentials.save(
      GitHubCredentialRecord(
        userId: user.id,
        tokens: authorized.tokens,
        generation: generation,
      ),
    );
    await credentials.clearMarker(user.id);
    _providers.remove(user.id);
    final List<SyncAccount> all = await store.load();
    // One connected account per device (owner, 2026-11-29): another one is
    // disconnected here, which the UI asked the user about first.
    for (final SyncAccount a in all) {
      if (a.provider == githubProvider && a.id != user.id && a.connected) {
        await credentials.forget(a.id);
        _providers.remove(a.id)?.invalidate();
      }
    }
    await store.save(<SyncAccount>[
      for (final SyncAccount a in all)
        if (a.provider != githubProvider || a.id != user.id)
          a.provider == githubProvider ? a.copyWith(connected: false) : a,
      SyncAccount(
        provider: githubProvider,
        id: user.id,
        login: user.login,
        connected: true,
      ),
    ]);
    _changes.add(null);
  }

  /// Disconnect on this device (ADR-017, section 7): deletes this device's
  /// credential and marks the account not connected. Vaults, histories,
  /// and bindings stay. Nothing is revoked on GitHub: Plumo cannot, and
  /// never claims to (owner, 2026-11-29).
  Future<void> disconnect(int userId) async {
    await credentials.forget(userId);
    _providers.remove(userId)?.invalidate();
    await _update(
      userId,
      (SyncAccount a) => a.copyWith(connected: false, clearReconnect: true),
    );
  }

  /// Records that [userId] must connect again.
  Future<void> markReconnect(int userId, ReconnectReason reason) => _update(
    userId,
    (SyncAccount a) => a.copyWith(reconnectReason: reason.name),
  );

  Future<void> _update(
    int userId,
    SyncAccount Function(SyncAccount) change,
  ) async {
    final List<SyncAccount> all = await store.load();
    bool changed = false;
    final List<SyncAccount> next = <SyncAccount>[
      for (final SyncAccount a in all)
        if (a.provider == githubProvider && a.id == userId)
          () {
            final SyncAccount c = change(a);
            changed = changed || c != a;
            return c;
          }()
        else
          a,
    ];
    if (changed) {
      await store.save(next);
      _changes.add(null);
    }
  }

  /// The one credential provider of [userId] in this process.
  GitHubCredentialProvider providerFor(int userId) => _providers.putIfAbsent(
    userId,
    () => GitHubCredentialProvider(
      userId: userId,
      credentials: credentials,
      refresh: (String token) => _oauth.refresh(token),
      lock: lock,
      gitHost: endpoints.gitHost,
      now: _now,
    ),
  );

  /// Runs [call] with a valid token of the connected account. A 401 is
  /// refreshed once and the call repeated; a reconnect is recorded.
  Future<T> withToken<T>(Future<T> Function(String token) call) async {
    final SyncAccount? a = await account();
    if (a == null || !a.connected) {
      throw const GitHubAccessFailure('Connect GitHub first.', reconnect: true);
    }
    final GitHubCredentialProvider provider = providerFor(a.id);
    for (int attempt = 0; ; attempt++) {
      final CredentialPreparation p = await provider.prepare(
        force: attempt > 0,
      );
      switch (p) {
        case CredentialReconnectRequired(:final ReconnectReason reason):
          await markReconnect(a.id, reason);
          throw GitHubAccessFailure(reconnectMessage(reason), reconnect: true);
        case CredentialUnavailable(:final String message):
          throw GitHubAccessFailure(message);
        case CredentialReady(:final String accessToken):
          try {
            return await call(accessToken);
          } on GitHubFailure catch (f) {
            if (f.kind == GitHubFailureKind.unauthorized && attempt == 0) {
              provider.invalidate();
              continue;
            }
            if (f.kind == GitHubFailureKind.unauthorized) {
              await markReconnect(a.id, ReconnectReason.rejected);
              throw GitHubAccessFailure(
                reconnectMessage(ReconnectReason.rejected),
                reconnect: true,
              );
            }
            rethrow;
          }
      }
    }
  }

  /// The installations the connected account can use (ADR-017, section 2).
  Future<List<GitHubInstallation>> installations() =>
      withToken(api.installations);

  Future<List<GitHubRepository>> repositoriesOf(int installationId) =>
      withToken((String t) => api.installationRepositories(t, installationId));

  Future<GitHubRepository> repository(int id) =>
      withToken((String t) => api.repository(t, id));

  /// A new empty private repository; `private: true` is always sent.
  Future<GitHubRepository> createRepository({
    required String name,
    String? organization,
  }) => withToken(
    (String t) =>
        api.createRepository(t, name: name, organization: organization),
  );

  Future<List<String>> vaultBranches(GitHubRepository repository) =>
      withToken((String t) => api.vaultBranches(t, repository));

  Future<Uint8List?> fileBytes(
    GitHubRepository repository,
    String path, {
    required String ref,
  }) => withToken((String t) => api.fileBytes(t, repository, path, ref: ref));

  /// Where the user installs the app on an account, choosing its
  /// repositories (ADR-017, section 2).
  Uri get installUrl =>
      endpoints.web.replace(path: '/apps/${app!.slug}/installations/new');

  /// Where the user reviews and revokes Plumo's authorization (ADR-017,
  /// section 7). Plumo cannot revoke it itself.
  Uri get authorizedAppsUrl =>
      endpoints.web.replace(path: '/settings/apps/authorizations');

  /// Where the repository access of [installation] is managed.
  Uri installationSettingsUrl(GitHubInstallation installation) =>
      endpoints.web.replace(
        path: installation.organization
            ? '/organizations/${installation.accountLogin}/settings/'
                  'installations/${installation.id}'
            : '/settings/installations/${installation.id}',
      );

  void dispose() => unawaited(_changes.close());
}

/// What the user reads for each reason (ADR-017, section 6).
String reconnectMessage(ReconnectReason reason) => switch (reason) {
  ReconnectReason.noCredential || ReconnectReason.unreadable =>
    'This device no longer has its GitHub connection. Connect again; your '
        'vaults stay linked.',
  ReconnectReason.refreshExpired =>
    'The GitHub connection expired after six months without use. Connect '
        'again; your vaults stay linked.',
  ReconnectReason.revokedOrUsedElsewhere =>
    'Your GitHub connection was used elsewhere or revoked. Connect again, '
        'and revoke Plumo on GitHub if you did not do this.',
  ReconnectReason.lostDuringRefresh =>
    'The GitHub connection was interrupted while it was being renewed. '
        'Connect again; your vaults stay linked.',
  ReconnectReason.rejected => 'GitHub refused the connection. Connect again.',
};
