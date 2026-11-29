/// Takes secrets out of text before it can reach a log, an error, a
/// `toString`, or the UI (ADR-017, section 6). One helper for every
/// adapter that touches credentials: the GitHub REST client, the device
/// flow, the credential store, and the Git adapter.
library;

final RegExp _githubToken = RegExp(r'gh[oupsr]_[A-Za-z0-9_]+');
final RegExp _authorization = RegExp(
  r'''(authorization["']?\s*[:=]\s*)(["']?)[^\r\n"',}]*''',
  caseSensitive: false,
);
final RegExp _secretField = RegExp(
  r'''(["']?(?:access_token|refresh_token|device_code|client_secret|token|password|secret)["']?\s*[:=]\s*)(["']?)[^"'&\s,}]+''',
  caseSensitive: false,
);
final RegExp _urlUserInfo = RegExp(r'([a-z][a-z0-9+.-]*://)[^/@\s]+@');

const String redacted = '<redacted>';

/// [text] with GitHub tokens (`ghu_`, `ghr_`, `gho_`, `ghp_`, `ghs_`),
/// `Authorization` values, secret-named fields of JSON and form bodies,
/// and user info in URLs replaced.
String redactSecrets(String text) => text
    .replaceAllMapped(_urlUserInfo, (Match m) => '${m[1]}$redacted@')
    .replaceAll(_githubToken, redacted)
    .replaceAllMapped(_authorization, (Match m) => '${m[1]}${m[2]}$redacted')
    .replaceAllMapped(_secretField, (Match m) => '${m[1]}${m[2]}$redacted');
