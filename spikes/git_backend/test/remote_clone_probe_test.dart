// M5 slice 4, a diagnostic: what each candidate's clone leaves behind when
// the remote has one branch and its HEAD names a branch that does not exist
// (an empty GitHub repository after the first push of another branch).
// Skipped unless the private test repository is configured.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_backend/remote_backends.dart';
import 'package:git_backend/secrets.dart';
import 'package:path/path.dart' as p;

void main() {
  final SpikeSecrets secrets = SpikeSecrets.load();
  test(
    'clone of a remote whose HEAD names a missing branch',
    () async {
      final Redactor redactor = Redactor(secrets.secretValues);
      final String user = secrets['PLUMO_M5_USER'] ?? 'x-access-token';
      Credential? creds(String _) =>
          (user: user, secret: secrets['PLUMO_M5_TOKEN']!);
      final Directory work = Directory.systemTemp.createTempSync(
        'plumo_m5_cp_',
      );
      final Git2dartRemote git = Git2dartRemote(creds, redactor);
      final String one = p.join(work.path, 'one');
      final String branch =
          'm5-spike/probe-${DateTime.now().millisecondsSinceEpoch}';
      try {
        expect(
          await git.clone(secrets['PLUMO_M5_REPO_URL']!, one),
          isA<Succeeded>(),
        );
        git.createBranch(one, branch);
        git.commitFile(one, 'probe.txt', 'probe\n');
        expect(await git.push(one, branch), isA<Succeeded>());

        for (final RemoteBackend b in <RemoteBackend>[
          git,
          GitDartRemote(creds, redactor),
        ]) {
          final String two = p.join(work.path, 'two-${b.name}');
          final RemoteOutcome out = await b.clone(
            secrets['PLUMO_M5_REPO_URL']!,
            two,
          );
          final ProcessResult heads = Process.runSync('git', <String>[
            'for-each-ref',
            '--format=%(refname)',
          ], workingDirectory: two);
          final ProcessResult head = Process.runSync('git', <String>[
            'symbolic-ref',
            'HEAD',
          ], workingDirectory: two);
          // ignore: avoid_print
          print(
            'PLUMO_M5_CLONE ${b.name}: $out | HEAD ${('${head.stdout}').trim()} '
            '| refs ${('${heads.stdout}').trim().replaceAll('\n', ', ')}',
          );
        }
      } finally {
        await git.deleteRemoteBranch(one, branch);
        try {
          work.deleteSync(recursive: true);
        } on FileSystemException {
          // Handles may still be open on Windows.
        }
      }
      // Reference to keep the import used for g2 types in future probes.
      expect(g2.Libgit2.version, isNotEmpty);
    },
    skip: secrets.hasRepository
        ? false
        : 'no private test repository configured',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
