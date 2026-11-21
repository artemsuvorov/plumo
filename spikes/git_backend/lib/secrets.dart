// M5 slice 4: test credentials for the remote checks, and their redaction.
//
// Values come from environment variables, or from `.secrets.local` in the
// spike folder (git-ignored), as `KEY=value` lines. They are never printed,
// logged, written into URLs, fixtures, or commits. Every message the remote
// checks produce passes through [Redactor.scrub] first.
//
// Keys:
//   PLUMO_M5_REPO_URL       https URL of the private test repository
//   PLUMO_M5_USER           GitHub user name for HTTPS (any non-empty value
//                           works with a fine-grained token)
//   PLUMO_M5_TOKEN          a valid fine-grained token, limited to that
//                           repository, contents read and write
//   PLUMO_M5_TOKEN_REVOKED  optional: a token that was revoked
//   PLUMO_M5_TOKEN_EXPIRED  optional: a token that has expired

import 'dart:io';

final class SpikeSecrets {
  SpikeSecrets._(this._values);

  final Map<String, String> _values;

  static const List<String> keys = <String>[
    'PLUMO_M5_REPO_URL',
    'PLUMO_M5_USER',
    'PLUMO_M5_TOKEN',
    'PLUMO_M5_TOKEN_REVOKED',
    'PLUMO_M5_TOKEN_EXPIRED',
  ];

  /// Environment first, then [file] (by default `.secrets.local` in the
  /// current directory, which is the spike folder under `flutter test`).
  static SpikeSecrets load({File? file}) {
    final Map<String, String> values = <String, String>{};
    final File f = file ?? File('.secrets.local');
    if (f.existsSync()) {
      for (final String line in f.readAsLinesSync()) {
        final int eq = line.indexOf('=');
        if (eq <= 0 || line.trimLeft().startsWith('#')) {
          continue;
        }
        values[line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
      }
    }
    for (final String key in keys) {
      final String? env = Platform.environment[key];
      if (env != null && env.isNotEmpty) {
        values[key] = env;
      }
    }
    return SpikeSecrets._(values);
  }

  /// For values passed in explicitly, as on a device where the test reads
  /// them from a file pushed to app storage.
  static SpikeSecrets fromMap(Map<String, String> values) =>
      SpikeSecrets._(Map<String, String>.of(values));

  String? operator [](String key) {
    final String? v = _values[key];
    return v == null || v.isEmpty ? null : v;
  }

  bool get hasRepository =>
      this['PLUMO_M5_REPO_URL'] != null && this['PLUMO_M5_TOKEN'] != null;

  /// Every secret value, for redaction.
  Iterable<String> get secretValues => <String?>[
    this['PLUMO_M5_TOKEN'],
    this['PLUMO_M5_TOKEN_REVOKED'],
    this['PLUMO_M5_TOKEN_EXPIRED'],
  ].whereType<String>();

  /// Which keys are set, never their values.
  @override
  String toString() =>
      'SpikeSecrets(${keys.where((String k) => this[k] != null).join(', ')})';
}

/// Replaces every known secret, and anything that looks like a GitHub token
/// or a credential inside a URL, in text that may be shown or logged.
final class Redactor {
  Redactor(Iterable<String> secrets)
    : _secrets = secrets.where((String s) => s.length >= 8).toList();

  final List<String> _secrets;

  static final RegExp _tokenShape = RegExp(
    r'\b(github_pat_[A-Za-z0-9_]{20,}|gh[pousr]_[A-Za-z0-9]{20,})\b',
  );
  static final RegExp _urlUserInfo = RegExp(r'(https?://)[^/@\s]+@');

  String scrub(Object? message) {
    String text = '$message';
    for (final String s in _secrets) {
      text = text.replaceAll(s, '<redacted>');
    }
    return text
        .replaceAll(_tokenShape, '<redacted>')
        .replaceAllMapped(_urlUserInfo, (Match m) => '${m[1]}<redacted>@');
  }

  /// Whether [text] still contains a known secret.
  bool leaks(String text) => _secrets.any(text.contains);
}
