// M5 slice 4 on the Windows host: both candidates against the private test
// repository, with the token from the credential callback and TLS
// verification on. Skipped unless PLUMO_M5_REPO_URL and PLUMO_M5_TOKEN are
// set (environment or the git-ignored .secrets.local). See
// lib/remote_scenarios.dart for the checks.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/remote_backends.dart';
import 'package:git_backend/remote_scenarios.dart';
import 'package:git_backend/secrets.dart';
import 'package:path/path.dart' as p;

void main() {
  final SpikeSecrets secrets = SpikeSecrets.load();
  final Redactor redactor = Redactor(secrets.secretValues);
  final String user = secrets['PLUMO_M5_USER'] ?? 'x-access-token';

  final Map<String, MakeBackend> backends = <String, MakeBackend>{
    'git2dart': (CredentialProvider c, Redactor r, {String? proxy}) =>
        Git2dartRemote(c, r, proxy: proxy),
    'git_dart': (CredentialProvider c, Redactor r, {String? proxy}) =>
        GitDartRemote(c, r, proxy: proxy),
  };

  for (final MapEntry<String, MakeBackend> b in backends.entries) {
    test(
      '${b.key} against the private test repository',
      () async {
        final Directory work = Directory.systemTemp.createTempSync(
          'plumo_m5_remote_',
        );
        try {
          final List<Check> checks = await runPrivateChecks(
            backendName: b.key,
            make: b.value,
            secrets: secrets,
            work: work,
            cleanup: Git2dartRemote(
              (_) => (user: user, secret: secrets['PLUMO_M5_TOKEN']!),
              redactor,
            ),
          );
          for (final Check c in checks) {
            // ignore: avoid_print
            print('PLUMO_M5_REMOTE ${b.key} $c');
          }
          // Interrupted operations left both repositories consistent, as
          // command-line Git checks them (no credentials needed for fsck).
          for (final String name in <String>['one', 'two']) {
            final String dir = p.join(work.path, name);
            if (Directory(dir).existsSync()) {
              final ProcessResult fsck = Process.runSync(
                'git',
                <String>['fsck', '--no-progress'],
                workingDirectory: dir,
                environment: <String, String>{'GIT_CONFIG_NOSYSTEM': '1'},
              );
              // ignore: avoid_print
              print(
                'PLUMO_M5_REMOTE ${b.key} fsck $name: exit ${fsck.exitCode}',
              );
              expect(fsck.exitCode, 0, reason: redactor.scrub(fsck.stderr));
            }
          }
          expect(
            checks.where((Check c) => !c.passed).map((Check c) => '$c'),
            isEmpty,
          );
        } finally {
          try {
            work.deleteSync(recursive: true);
          } on FileSystemException {
            // A library may still hold a handle on Windows.
          }
        }
      },
      skip: secrets.hasRepository
          ? false
          : 'no private test repository configured',
      timeout: const Timeout(Duration(minutes: 10)),
    );
  }
}
