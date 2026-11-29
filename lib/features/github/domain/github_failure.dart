/// Why a call to GitHub failed, told apart for the user (ADR-017, section
/// 8, "Diagnosing missing access"). Messages are redacted before they are
/// stored here.
library;

enum GitHubFailureKind {
  /// No network, or GitHub's host could not be found.
  offline,

  /// The connection failed, dropped, or timed out.
  connection,

  /// GitHub's certificate was refused (verification is never off).
  tls,

  /// 401: the token is expired, revoked, or not a token.
  unauthorized,

  /// 403 without a rate limit: the app or the user lacks a permission, or
  /// the resource is outside the installation.
  forbidden,

  /// 403 from an organization that requires single sign-on for the token.
  ssoRequired,

  /// 404 or 410.
  notFound,

  /// A primary or secondary rate limit.
  rateLimited,

  /// 422: the request was understood and refused, such as a taken name.
  validation,

  /// 5xx, or a redirect Plumo does not follow.
  server,

  /// A reply Plumo cannot read.
  malformed,
}

final class GitHubFailure implements Exception {
  const GitHubFailure(
    this.kind,
    this.message, {
    this.status,
    this.acceptedPermissions = const <String>[],
    this.retryAt,
  });

  final GitHubFailureKind kind;

  /// What happened, redacted; for details and logs, not as the user's
  /// message.
  final String message;

  final int? status;

  /// From `X-Accepted-GitHub-Permissions` on a 403: what the endpoint
  /// accepts, alternatives separated by `;` in the header, kept as given.
  final List<String> acceptedPermissions;

  /// For a rate limit: when to try again, if GitHub said.
  final DateTime? retryAt;

  @override
  String toString() =>
      'GitHubFailure(${kind.name}${status == null ? '' : ' $status'}: '
      '$message)';
}
