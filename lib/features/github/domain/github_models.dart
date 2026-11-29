/// What Plumo knows about GitHub (ADR-017). Plain values: no HTTP, no
/// Flutter, no Git. Identity is always the immutable numeric ID; logins and
/// full names are for display only (owner, 2026-11-29).
library;

/// Where GitHub is. Production uses [GitHubEndpoints.github]; tests point
/// both at a fake server on this device.
final class GitHubEndpoints {
  const GitHubEndpoints({
    required this.web,
    required this.api,
    required this.gitHost,
    this.gitOnThisDevice = false,
  });

  /// github.com itself.
  static final GitHubEndpoints github = GitHubEndpoints(
    web: Uri.parse('https://github.com'),
    api: Uri.parse('https://api.github.com'),
    gitHost: 'github.com',
  );

  /// The site of the device flow and the installation pages.
  final Uri web;

  /// The REST API.
  final Uri api;

  /// The host of HTTPS clone URLs.
  final String gitHost;

  /// For the end-to-end suite only (M7, 2026-11-30): clone URLs are
  /// folders on this device, local bare repositories that stand in for
  /// GitHub's Git, while the REST API is a fake server. Never set for
  /// [github]: there, only HTTPS clone URLs on [gitHost] are used, and no
  /// token is given to any other URL.
  final bool gitOnThisDevice;

  /// The only verification page Plumo shows or opens (ADR-017, section 1).
  Uri get verificationUri => web.replace(path: '/login/device');
}

/// The build's GitHub App: non-secret configuration from the composition
/// root (ADR-017, section 8). No client secret exists anywhere.
final class GitHubAppConfig {
  const GitHubAppConfig({required this.clientId, required this.slug});

  /// From `--dart-define`; null when the build has none.
  static GitHubAppConfig? fromEnvironment() {
    const String id = String.fromEnvironment('PLUMO_GITHUB_CLIENT_ID');
    const String slug = String.fromEnvironment('PLUMO_GITHUB_APP_SLUG');
    return id.isEmpty || slug.isEmpty
        ? null
        : const GitHubAppConfig(clientId: id, slug: slug);
  }

  final String clientId;

  /// The app's name in its URLs (`github.com/apps/<slug>`).
  final String slug;
}

final class GitHubUser {
  const GitHubUser({required this.id, required this.login});

  /// Immutable; identifies the account.
  final int id;

  /// Can change; display only.
  final String login;

  @override
  bool operator ==(Object other) =>
      other is GitHubUser && other.id == id && other.login == login;

  @override
  int get hashCode => Object.hash(id, login);

  @override
  String toString() => 'GitHubUser($id, $login)';
}

/// An installation of the app on one account (ADR-017, section 2).
final class GitHubInstallation {
  const GitHubInstallation({
    required this.id,
    required this.accountId,
    required this.accountLogin,
    required this.organization,
    required this.allRepositories,
  });

  final int id;
  final int accountId;
  final String accountLogin;

  /// Installed on an organization, not a personal account.
  final bool organization;

  /// "All repositories", rather than "Only select repositories".
  final bool allRepositories;

  @override
  String toString() => 'GitHubInstallation($id on $accountLogin)';
}

final class GitHubRepository {
  const GitHubRepository({
    required this.id,
    required this.ownerId,
    required this.ownerLogin,
    required this.name,
    required this.private,
    required this.cloneUrl,
    this.defaultBranch,
  });

  /// Immutable; what a binding means by its repository (owner,
  /// 2026-11-29).
  final int id;
  final int ownerId;
  final String ownerLogin;
  final String name;
  final bool private;

  /// The HTTPS clone URL, never with credentials.
  final String cloneUrl;

  /// Null for an empty repository.
  final String? defaultBranch;

  String get fullName => '$ownerLogin/$name';

  @override
  String toString() => 'GitHubRepository($id, $fullName)';
}

/// A user access token and its refresh token, as GitHub issued them, with
/// the expiries computed from the time of issue (ADR-017, section 6).
final class GitHubTokenPair {
  const GitHubTokenPair({
    required this.accessToken,
    required this.accessExpiresAt,
    required this.refreshToken,
    required this.refreshExpiresAt,
  });

  final String accessToken;
  final DateTime accessExpiresAt;
  final String refreshToken;
  final DateTime refreshExpiresAt;

  @override
  String toString() =>
      'GitHubTokenPair(<secret> until $accessExpiresAt, '
      '<secret> until $refreshExpiresAt)';
}

/// A code GitHub issued after the user pressed Connect.
final class DeviceCode {
  const DeviceCode({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresAt,
    required this.interval,
  });

  /// Secret: whoever polls with it receives the token.
  final String deviceCode;

  /// What the user types on GitHub, such as `WDJB-MJHT`.
  final String userCode;

  /// Always exactly [GitHubEndpoints.verificationUri]; checked on receipt.
  final Uri verificationUri;

  final DateTime expiresAt;

  /// The least time between two polls.
  final Duration interval;

  @override
  String toString() =>
      'DeviceCode(<secret>, $userCode, $verificationUri, until $expiresAt)';
}
