// The hosted-transport gate on a release build (M7, slice 1; ADR-014,
// section 8). Flutter Driver does not run release builds, so this is an app
// entry point of its own, like the sync kill harness:
//
//   flutter build windows --release -t integration_test_network/transport_release_harness.dart
//   build\windows\x64\runner\Release\plumo.exe <results.json>
//
//   PLUMO_ABI=arm64-v8a flutter build apk --release --target-platform android-arm64 \
//     -t integration_test_network/transport_release_harness.dart
//   adb install -r build/app/outputs/flutter-apk/app-release.apk
//   adb shell am start -n <package>/.MainActivity; adb logcat -s flutter
//
// It runs M6's stall matrix through the worker with both timeouts at 3 s,
// checks that an untrusted certificate is refused, fetches from github.com
// over TLS with verification on (a public repository, no credential),
// reaches api.github.com through the REST client's own trust store, and
// reports the gate's own answer for the loaded libgit2. Each result is a
// PLUMO_RELEASE line in the log and, on Windows, an entry of the results
// file. Exit code 0 when every case is as expected.
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/github_failure.dart';
import 'package:plumo/features/sync/data/git/android_ca_bundle.dart';
import 'package:plumo/features/sync/data/git/git_worker.dart';
import 'package:plumo/features/sync/data/git/libgit2_direct.dart';
import 'package:plumo/features/sync/data/git/loaded_libgit2.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

import '../test/features/sync/support/transport_servers.dart';

const TransportTimeouts _short = TransportTimeouts(
  connect: Duration(seconds: 3),
  server: Duration(seconds: 3),
);
const String _target = 'vaults/release-harness';

/// Every stall must end well within this, near its 3 s timeout.
const Duration _bound = Duration(seconds: 20);

final Map<String, Object?> _results = <String, Object?>{};
bool _ok = true;

void _report(String name, bool pass, String detail) {
  _ok = _ok && pass;
  _results[name] = <String, Object?>{'pass': pass, 'detail': detail};
  // Read from logcat on Android, from the results file on Windows.
  // ignore: avoid_print
  print('PLUMO_RELEASE $name ${pass ? 'PASS' : 'FAIL'} $detail');
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final Directory root = (await getTemporaryDirectory()).createTempSync(
    'plumo_release_',
  );
  try {
    await _run(root);
  } on Object catch (error, stack) {
    _report('harness', false, '$error\n$stack');
  } finally {
    root.deleteSync(recursive: true);
  }
  _results['abi'] = '${Abi.current()}';
  _results['ok'] = _ok;
  if (args.isNotEmpty) {
    File(args.first).writeAsStringSync(jsonEncode(_results));
  }
  // ignore: avoid_print
  print('PLUMO_RELEASE DONE ${_ok ? 'PASS' : 'FAIL'} ${Abi.current()}');
  exit(_ok ? 0 : 1);
}

Future<void> _run(Directory root) async {
  final HostedTransport gate = await checkHostedTransport();
  _report('gate', gate.allowed, '$gate');

  String? caBundle;
  if (Platform.isAndroid) {
    caBundle = await androidCaBundle();
  }
  setTransportTimeouts(_short);
  int n = 0;

  Future<GitWorker> device(String url) async {
    final String name = 'd${n++}';
    final String vault = p.join(root.path, name);
    Directory(vault).createSync();
    final GitWorker w = await GitWorker.open(
      GitRepositoryLocation(
        gitDir: p.join(root.path, 'sync', '$name.git'),
        vaultRoot: vault,
        target: _target,
      ),
      create: true,
      caBundle: caBundle,
    );
    await w.setRemote(url);
    return w;
  }

  Future<void> stall(String name, String url) async {
    final GitWorker w = await device(url);
    try {
      final Stopwatch watch = Stopwatch()..start();
      final FetchOutcome o = await w.fetch(_target);
      watch.stop();
      _report(
        name,
        o is FetchFailed && watch.elapsed < _bound,
        '${watch.elapsedMilliseconds} ms: $o',
      );
    } finally {
      await w.close();
    }
  }

  final StallingServer silent = await StallingServer.start();
  await stall('server-stall', 'http://127.0.0.1:${silent.port}/r.git');
  await stall('tls-stall', 'https://127.0.0.1:${silent.port}/r.git');
  await silent.close();

  await stall('connect', 'http://10.255.255.1:9/r.git');

  final PartialResponseServer partial = await PartialResponseServer.start();
  await stall('partial-response', 'http://127.0.0.1:${partial.port}/r.git');
  await partial.close();

  await stall('dns', 'https://plumo-test.invalid/r.git');

  final SelfSignedServer selfSigned = await SelfSignedServer.start();
  {
    final GitWorker w = await device(
      'https://127.0.0.1:${selfSigned.port}/r.git',
    );
    final FetchOutcome o = await w.fetch(_target);
    await w.close();
    _report(
      'self-signed',
      o is FetchFailed &&
          o.failure.kind == TransportFailureKind.tls &&
          selfSigned.requests == 0,
      '$o',
    );
  }
  await selfSigned.close();

  final UploadStallServer upload = await UploadStallServer.start();
  {
    final GitWorker w = await device('http://127.0.0.1:${upload.port}/r.git');
    final Random random = Random(7);
    final Set<String> notes = <String>{};
    for (int i = 0; i < 24; i++) {
      File(p.join(root.path, 'd${n - 1}', 'big$i.md')).writeAsBytesSync(<int>[
        for (int b = 0; b < 1 << 20; b++) random.nextInt(256),
      ]);
      notes.add('big$i.md');
    }
    final Revision r = await w.prepareResult(
      paths: notes,
      parents: <Revision>[],
      anchor: 'step',
      message: CommitMessages.sync,
    );
    await w.advance(_target, expected: null, next: r);
    final Stopwatch watch = Stopwatch()..start();
    final PushOutcome o = await w.push(_target);
    watch.stop();
    await w.close();
    _report(
      'upload-stall',
      o is PushUncertain && watch.elapsed < const Duration(seconds: 60),
      '${watch.elapsedMilliseconds} ms, ${upload.received} bytes read: $o',
    );
  }
  await upload.close();

  // The REST client's own trust (Dart's, not libgit2's bundle) against
  // api.github.com, with no token: a public endpoint answers.
  {
    final GitHubHttp http = GitHubHttp();
    try {
      final GitHubReply reply = await http.send(
        'GET',
        Uri.parse('https://api.github.com/zen'),
      );
      _report('rest-tls', reply.ok, 'HTTP ${reply.status}');
    } on GitHubFailure catch (f) {
      // A rate limit still proves the TLS handshake.
      _report('rest-tls', f.kind == GitHubFailureKind.rateLimited, '$f');
    } finally {
      http.close();
    }
  }

  // github.com over TLS, verification on, no credential: a target that a
  // public repository does not have comes back as no revision.
  {
    final GitWorker w = await device(
      'https://github.com/octocat/Hello-World.git',
    );
    final Stopwatch watch = Stopwatch()..start();
    final FetchOutcome o = await w.fetch(_target);
    watch.stop();
    await w.close();
    _report(
      'github-tls',
      o is Fetched && o.remote == null,
      '${watch.elapsedMilliseconds} ms: $o',
    );
  }
}
