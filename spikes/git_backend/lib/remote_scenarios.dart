// M5 slice 4: the checks against the private test repository, shared by the
// Windows host test and the Android device test. Each run uses its own
// disposable branch (`m5-spike/<backend>-<random>`) and deletes it at the
// end; the repository's other branches are never touched.

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'cutting_proxy.dart';
import 'remote_backends.dart';
import 'secrets.dart';

final class Check {
  Check(this.name, this.passed, this.detail);
  final String name;
  final bool passed;
  final String detail;
  @override
  String toString() => '${passed ? 'PASS' : 'FAIL'} $name: $detail';
}

typedef MakeBackend = RemoteBackend Function(
  CredentialProvider credentials,
  Redactor redactor, {
  String? proxy,
});

String _random(int n) {
  final Random r = Random.secure();
  const String c = 'abcdefghijklmnopqrstuvwxyz0123456789';
  return List<String>.generate(n, (_) => c[r.nextInt(c.length)]).join();
}

/// No file under [gitDir] may contain any secret.
String? _leakIn(String gitDir, Redactor redactor) {
  for (final FileSystemEntity e in Directory(
    gitDir,
  ).listSync(recursive: true)) {
    if (e is File && e.lengthSync() < 4 << 20) {
      if (redactor.leaks(String.fromCharCodes(e.readAsBytesSync()))) {
        return e.path;
      }
    }
  }
  return null;
}

Future<List<Check>> runPrivateChecks({
  required String backendName,
  required MakeBackend make,
  required SpikeSecrets secrets,
  required Directory work,
  required Git2dartRemote cleanup,
}) async {
  final List<Check> checks = <Check>[];
  final String url = secrets['PLUMO_M5_REPO_URL']!;
  final String user = secrets['PLUMO_M5_USER'] ?? 'x-access-token';
  final Redactor redactor = Redactor(secrets.secretValues);
  final List<String> asked = <String>[];
  Credential? valid(String u) {
    asked.add(u);
    return (user: user, secret: secrets['PLUMO_M5_TOKEN']!);
  }

  void record(String name, bool ok, Object detail) {
    final String d = redactor.scrub(detail);
    checks.add(Check(name, ok && !redactor.leaks(d), d));
  }

  final String branch = 'm5-spike/$backendName-${_random(8)}';
  final RemoteBackend git = make(valid, redactor);
  final String one = p.join(work.path, 'one');
  final String two = p.join(work.path, 'two');

  // 1. Clone with the token from the callback.
  RemoteOutcome out = await git.clone(url, one);
  record(
    'clone over HTTPS with the credential callback',
    out is Succeeded,
    out,
  );
  if (out is! Succeeded) {
    return checks;
  }
  record(
    'no URL carried a credential',
    asked.every((String u) => Uri.parse(u).userInfo.isEmpty),
    '${asked.length} credential requests',
  );
  final String? leak = _leakIn(p.join(one, '.git'), redactor);
  record(
    'no credential stored in the repository',
    leak == null,
    leak ?? 'none',
  );

  try {
    // 2. Push a new disposable branch.
    git.createBranch(one, branch);
    git.commitFile(one, 'spike-a.txt', 'A ${DateTime.now()}\n');
    final String? a = git.resolve(one, 'HEAD');
    out = await git.push(one, branch);
    record('push a new branch', out is Succeeded, out);

    // 3. A second clone takes the branch and pushes B on top.
    out = await git.clone(url, two);
    record('second clone', out is Succeeded, out);
    git.createBranch(two, branch, from: 'refs/remotes/origin/$branch');
    record(
      'second clone sees the first push',
      git.resolve(two, 'HEAD') == a,
      'HEAD ${git.resolve(two, 'HEAD')}',
    );
    git.commitFile(two, 'spike-b.txt', 'B\n');
    final String? b = git.resolve(two, 'HEAD');
    out = await git.push(two, branch);
    record('fast-forward push', out is Succeeded, out);

    // 4. The first clone has diverged: its push must be refused, and the
    // remote must still hold B.
    git.commitFile(one, 'spike-c.txt', 'C\n');
    out = await git.push(one, branch);
    record(
      'non-fast-forward push is refused',
      out is Failed && out.kind == FailureKind.rejected,
      out,
    );
    out = await git.fetch(one);
    final String? remoteTip = git.resolve(one, 'refs/remotes/origin/$branch');
    record(
      'refused push did not overwrite the remote',
      out is Succeeded && remoteTip == b,
      'fetch $out, remote tip ${remoteTip == b ? 'is B' : remoteTip}',
    );

    // 5. Credentials that do not work.
    final String madeUp = 'github_pat_${_random(70)}';
    final Redactor withMadeUp = Redactor(<String>[
      ...secrets.secretValues,
      madeUp,
    ]);
    for (final ({String label, String? token}) bad
        in <({String label, String? token})>[
          (label: 'invalid', token: madeUp),
          (label: 'revoked', token: secrets['PLUMO_M5_TOKEN_REVOKED']),
          (label: 'expired', token: secrets['PLUMO_M5_TOKEN_EXPIRED']),
        ]) {
      if (bad.token == null) {
        record(
          '${bad.label} token is a controlled error',
          true,
          'not run: no ${bad.label} token configured',
        );
        continue;
      }
      final RemoteBackend wrong = make(
        (_) => (user: user, secret: bad.token!),
        withMadeUp,
      );
      out = await wrong.fetch(one);
      record(
        '${bad.label} token is a controlled error',
        out is Failed &&
            (out.kind == FailureKind.auth ||
                out.kind == FailureKind.notFound) &&
            !withMadeUp.leaks('$out'),
        out,
      );
    }

    // 6. An interrupted fetch leaves the repository as it was, and a later
    // fetch completes.
    final Uint8List big = Uint8List.fromList(
      List<int>.generate(1 << 20, (_) => Random.secure().nextInt(256)),
    );
    git.commitBytes(two, 'spike-big.bin', big);
    final String? big1 = git.resolve(two, 'HEAD');
    out = await git.push(two, branch);
    record('push about 1 MB', out is Succeeded, out);

    final CuttingProxy cutDown = await CuttingProxy.start(
      cutAfterDownload: 200 * 1024,
    );
    out = await make(valid, redactor, proxy: cutDown.url).fetch(one);
    await cutDown.close();
    record(
      'fetch cut halfway fails in a controlled way',
      out is Failed && cutDown.cuts > 0,
      '$out (cuts ${cutDown.cuts})',
    );
    record(
      'cut fetch left remote-tracking refs unchanged',
      git.resolve(one, 'refs/remotes/origin/$branch') == b,
      'tip ${git.resolve(one, 'refs/remotes/origin/$branch') == b ? 'still B' : 'moved'}',
    );
    out = await git.fetch(one);
    record(
      'next fetch completes',
      out is Succeeded &&
          git.resolve(one, 'refs/remotes/origin/$branch') == big1,
      out,
    );

    // 7. An interrupted push changes nothing on the remote, and a later
    // push completes.
    git.commitBytes(
      two,
      'spike-big.bin',
      List<int>.generate(1 << 20, (_) => Random.secure().nextInt(256)),
    );
    final String? big2 = git.resolve(two, 'HEAD');
    final CuttingProxy cutUp = await CuttingProxy.start(
      cutAfterUpload: 200 * 1024,
    );
    out = await make(valid, redactor, proxy: cutUp.url).push(two, branch);
    await cutUp.close();
    record(
      'push cut halfway fails in a controlled way',
      out is Failed && cutUp.cuts > 0,
      '$out (cuts ${cutUp.cuts})',
    );
    await git.fetch(one);
    record(
      'cut push left the remote unchanged',
      git.resolve(one, 'refs/remotes/origin/$branch') == big1,
      'tip ${git.resolve(one, 'refs/remotes/origin/$branch') == big1 ? 'unchanged' : 'moved'}',
    );
    out = await git.push(two, branch);
    await git.fetch(one);
    record(
      'next push completes',
      out is Succeeded &&
          git.resolve(one, 'refs/remotes/origin/$branch') == big2,
      out,
    );
  } finally {
    // Remove the disposable branch; other branches are never touched.
    final RemoteOutcome removed = await cleanup.deleteRemoteBranch(one, branch);
    // GitHub refuses to delete a repository's default branch, and makes the
    // first branch pushed into an empty repository the default. That one
    // branch stays; it is reported, not counted as a failure.
    final bool isDefault =
        removed is Failed &&
        '$removed'.toLowerCase().contains('default branch');
    record(
      'disposable branch deleted',
      removed is Succeeded || isDefault,
      isDefault ? 'kept: GitHub will not delete the default branch' : removed,
    );
  }
  return checks;
}
