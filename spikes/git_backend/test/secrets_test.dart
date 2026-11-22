// M5 slice 4: redaction of credentials in every message the remote checks
// produce. Offline; the values here are made up.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/remote_backends.dart';
import 'package:git_backend/secrets.dart';

void main() {
  const String fake =
      'github_pat_11AAAAAAA0FakeFakeFakeFakeFake_0123456789abcdef';

  test('known secrets, token shapes, and URL credentials are scrubbed', () {
    final Redactor r = Redactor(<String>[fake, 'short']);
    expect(r.scrub('refused $fake for x'), 'refused <redacted> for x');
    expect(r.scrub('ghp_${'a' * 36} leaked'), '<redacted> leaked');
    expect(
      r.scrub('https://user:$fake@github.com/o/r.git'),
      'https://<redacted>@github.com/o/r.git',
    );
    expect(r.leaks(r.scrub('x $fake y')), isFalse);
    // Too short to redact safely, and never a real token.
    expect(r.scrub('short'), 'short');
  });

  test('secrets load from a file without printing values', () {
    final Directory d = Directory.systemTemp.createTempSync('plumo_m5_sec_');
    final File f = File('${d.path}/.secrets.local')
      ..writeAsStringSync(
        '# comment\nPLUMO_M5_REPO_URL=https://github.com/o/r.git\n'
        'PLUMO_M5_TOKEN=$fake\n',
      );
    final SpikeSecrets s = SpikeSecrets.load(file: f);
    expect(s.hasRepository, isTrue);
    expect('$s', isNot(contains(fake)));
    expect('$s', contains('PLUMO_M5_TOKEN'));
    d.deleteSync(recursive: true);
  });

  test('classification of the messages seen from the libraries', () {
    expect(classify('certificate verify failed'), FailureKind.tls);
    expect(classify('unexpected http status code: 401'), FailureKind.auth);
    expect(
      classify('cannot push non-fast-forwardable reference'),
      FailureKind.rejected,
    );
    expect(
      classify('failed to resolve address for x.invalid'),
      FailureKind.network,
    );
    // A host name with "ssl" in it is not a TLS failure (seen on Android
    // when the release build had no INTERNET permission).
    expect(
      classify(
        'error: git_error_t.GIT_ERROR_NET: failed to resolve address for '
        'expired.badssl.com: No address associated with hostname',
      ),
      FailureKind.network,
    );
    expect(
      classify(
        "SocketException: Failed host lookup: 'self-signed.badssl.com' "
        '(OS Error: No address associated with hostname, errno = 7)',
      ),
      FailureKind.network,
    );
    expect(
      classify(
        'error: git_error_t.GIT_ERROR_SSL: the SSL certificate is invalid',
      ),
      FailureKind.tls,
    );
    expect(
      classify('GIT_ERROR_HTTP: unknown certificate check failure'),
      FailureKind.tls,
    );
    expect(
      classify('HandshakeException: Handshake error in client'),
      FailureKind.tls,
    );
    // Seen on the ARM64 emulator: dropped connections are network
    // failures, and a port number holding "403" is not an HTTP status.
    expect(
      classify(
        'SocketException: Connection reset by peer (OS Error: Connection '
        'reset by peer, errno = 104), address = untrusted-root.badssl.com, '
        'port = 40312',
      ),
      FailureKind.network,
    );
    expect(
      classify(
        'error: git_error_t.GIT_ERROR_OS: failed to connect to '
        'expired.badssl.com: Connection refused',
      ),
      FailureKind.network,
    );
    expect(classify('error: port = 54013, code 4011'), isNot(FailureKind.auth));
  });
}
