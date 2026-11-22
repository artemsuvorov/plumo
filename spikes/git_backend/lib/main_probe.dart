// M5: an on-device probe for release builds, started as the app's entry
// point (`flutter build apk --release -t lib/main_probe.dart`). Every line it
// logs starts with `PLUMO_M5_PROBE`; the last is `RESULT: PASS` or
// `RESULT: FAIL <n>`.
//
// It exists to prove what runs where. Built for `android-arm64` only and
// installed on an x86_64 emulator, the APK carries no x86_64 code, so the
// app can only run through the emulator's ARM64 translation. The probe logs
// the ABI the Dart VM was built for and the native libraries mapped into its
// own process, then runs:
//   - the local-operation matrix for both candidates in app-private storage;
//   - TLS checks (an anonymous public clone; badssl.com certificates);
//   - the private-repository checks, when test secrets were placed in the
//     app-specific external files folder as `m5.secrets` (deleted on read;
//     a release build is not debuggable, so `run-as` cannot reach app
//     storage);
//   - slice 8: HTTPS clones from the Git worker isolate, for both
//     candidates, and, when asked, the 2k/5k benchmarks.
//
// On Windows a release app has no console: with PLUMO_M5_PROBE_LOG set,
// every line is also appended to that file. PLUMO_M5_PROBE_BENCH (Windows)
// or a `bench` file in the external files folder (Android) lists the vault
// sizes to benchmark, such as `2000,5000`. PLUMO_M5_KILL_CONFIG runs the
// real process-termination child instead (lib/kill_child.dart).

import 'dart:ffi';
import 'dart:io';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'benchmark.dart';
import 'git_worker.dart';
import 'kill_child.dart';

import 'git2dart_backend.dart';
import 'git_dart_backend.dart';
import 'known_problems.dart';
import 'local_backend.dart';
import 'matrix_runner.dart';
import 'remote_backends.dart';
import 'remote_scenarios.dart';
import 'scenarios.dart';
import 'secrets.dart';

int _failures = 0;

void log(Object message) {
  // print() reaches logcat in release builds.
  // ignore: avoid_print
  print('PLUMO_M5_PROBE $message');
  final String? file = Platform.environment['PLUMO_M5_PROBE_LOG'];
  if (file != null) {
    File(file).writeAsStringSync(
      'PLUMO_M5_PROBE $message\n',
      mode: FileMode.append,
      flush: true,
    );
  }
}

void expectThat(bool ok, String what) {
  if (!ok) {
    _failures++;
  }
  log('${ok ? 'ok' : 'FAIL'}: $what');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.environment['PLUMO_M5_KILL_CONFIG'] != null) {
    await runKillChild();
    return;
  }
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('Plumo M5 probe: see logcat'))),
    ),
  );
  try {
    await _run();
  } on Object catch (error) {
    _failures++;
    log('FAIL: probe threw ${error.runtimeType}');
  }
  log(_failures == 0 ? 'RESULT: PASS' : 'RESULT: FAIL $_failures');
  if (Platform.isWindows &&
      Platform.environment['PLUMO_M5_PROBE_LOG'] != null) {
    exit(_failures == 0 ? 0 : 1);
  }
}

Future<void> _run() async {
  // 1. What is running.
  log('dart abi: ${Abi.current()}');
  log('dart version: ${Platform.version}');
  final List<String> maps = !Platform.isAndroid
      ? <String>[]
      : File('/proc/self/maps')
            .readAsLinesSync()
            .map((String l) => l.split(RegExp(r'\s+')).last)
            .where((String path) => path.endsWith('.so'))
            .toSet()
            .toList();
  for (final String lib in maps.where(
    (String l) =>
        l.contains('ndk_translation') ||
        l.contains('libgit2') ||
        l.contains('libflutter') ||
        l.contains('libapp') ||
        l.contains('libssl') ||
        l.contains('libcrypto') ||
        l.contains('libssh2') ||
        l.contains('sqlite'),
  )) {
    log('mapped: $lib');
  }
  final bool translated = maps.any((String l) => l.contains('ndk_translation'));
  log('ARM64 translation in this process: $translated');
  // Under translation, the app's ARM64 libraries are loaded by the
  // translator and do not appear in /proc/self/maps by name. The evidence
  // is the Dart VM's own ABI (compiled into the ARM64 libflutter and
  // libapp), the translator in the process, an APK that holds AArch64 code
  // only (checked on the host), and libgit2 calls that run below.
  expectThat(
    Abi.current() == (Platform.isAndroid ? Abi.androidArm64 : Abi.windowsX64),
    'Dart VM is ${Platform.isAndroid ? 'android_arm64' : 'windows_x64'}',
  );
  log('expected on an x86_64 emulator: translation present = $translated');

  await g2.PlatformSpecific.initialize();
  log('libgit2 ${g2.Libgit2.version} (an FFI call into the bundled libgit2)');

  // 2. Local operations in app-private storage.
  final Directory docs = Directory(
    p.join((await getApplicationDocumentsDirectory()).path, 'm5_probe'),
  );
  if (docs.existsSync()) {
    docs.deleteSync(recursive: true);
  }
  docs.createSync(recursive: true);
  final bool caseInsensitive = fileSystemIgnoresCase(docs);
  for (final MapEntry<String, LocalGitBackend Function()> b
      in <String, LocalGitBackend Function()>{
        'git2dart': Git2dartBackend.new,
        'git_dart': GitDartBackend.new,
      }.entries) {
    for (final Scenario s in scenarios()) {
      if (!s.when(caseInsensitive)) {
        continue;
      }
      final ScenarioResult r = runScenario(
        backend: b.value(),
        scenario: s,
        parent: docs,
        caseInsensitive: caseInsensitive,
      );
      final List<String> known =
          knownProblems[b.key]?[s.name] ?? const <String>[];
      expectThat(
        r.problems.join('\n') == known.join('\n'),
        'local ${b.key}: ${s.name}${known.isEmpty ? '' : ' (known defect)'}',
      );
    }
  }

  // 3. TLS, verification on.
  final Directory work = Directory(
    p.join((await getTemporaryDirectory()).path, 'm5_probe_remote'),
  );
  if (work.existsSync()) {
    work.deleteSync(recursive: true);
  }
  work.createSync(recursive: true);
  final Map<String, MakeBackend> remotes = <String, MakeBackend>{
    'git2dart': (CredentialProvider c, Redactor r, {String? proxy}) =>
        Git2dartRemote(c, r, proxy: proxy),
    'git_dart': (CredentialProvider c, Redactor r, {String? proxy}) =>
        GitDartRemote(c, r, proxy: proxy),
  };
  for (final MapEntry<String, MakeBackend> b in remotes.entries) {
    final RemoteBackend git = b.value((_) => null, Redactor(<String>[]));
    final RemoteOutcome ok = await git.clone(
      'https://github.com/octocat/Hello-World.git',
      p.join(work.path, '${b.key}-hello'),
    );
    log('${b.key} public clone: $ok');
    expectThat(ok is Succeeded, '${b.key}: HTTPS clone with TLS verified');
    for (final String host in <String>[
      'expired.badssl.com',
      'self-signed.badssl.com',
      'wrong.host.badssl.com',
      'untrusted-root.badssl.com',
    ]) {
      // badssl.com drops connections now and then (refused, reset). A
      // network failure says nothing about the certificate, so retry it;
      // only a TLS refusal passes.
      RemoteOutcome bad;
      int attempt = 0;
      do {
        attempt++;
        bad = await git.clone(
          'https://$host/repo.git',
          p.join(work.path, '${b.key}-$host-$attempt'),
        );
        log('${b.key} $host (attempt $attempt): $bad');
      } while (bad is Failed && bad.kind == FailureKind.network && attempt < 4);
      expectThat(
        bad is Failed && bad.kind == FailureKind.tls,
        '${b.key}: $host refused',
      );
    }
  }

  // 3b. Slice 8: the same from the Git worker isolate, where Plumo would
  // run Git: native libraries load there, and TLS is verified there too.
  for (final GitBackendKind kind in GitBackendKind.values) {
    final GitWorker w = await GitWorker.spawn(kind);
    try {
      await w.run<void>(
        CloneTo(
          'https://github.com/octocat/Hello-World.git',
          p.join(work.path, '${kind.name}-worker-hello'),
        ),
      );
      expectThat(true, '${kind.name} worker: HTTPS clone with TLS verified');
    } on Object catch (e) {
      expectThat(false, '${kind.name} worker: HTTPS clone ($e)');
    }
    try {
      await w.run<void>(
        CloneTo(
          'https://expired.badssl.com/repo.git',
          p.join(work.path, '${kind.name}-worker-expired'),
        ),
      );
      expectThat(false, '${kind.name} worker: expired certificate accepted');
    } on GitCommandFailed catch (e) {
      expectThat(
        classify(e.message) == FailureKind.tls,
        '${kind.name} worker: expired certificate refused (${e.message})',
      );
    }
    await w.shutdown();
  }

  // 3c. Benchmarks, when asked.
  String? sizes = Platform.environment['PLUMO_M5_PROBE_BENCH'];
  if (Platform.isAndroid) {
    final File f = File(
      p.join((await getExternalStorageDirectory())?.path ?? '', 'bench'),
    );
    if (f.existsSync()) {
      sizes = f.readAsStringSync().trim();
    }
  }
  if (sizes != null && sizes.isNotEmpty) {
    for (final int n in sizes.split(',').map(int.parse)) {
      for (final GitBackendKind kind in GitBackendKind.values) {
        final Directory bench = Directory(
          p.join(
            (await getTemporaryDirectory()).path,
            'm5_bench_${kind.name}_$n',
          ),
        );
        if (bench.existsSync()) {
          bench.deleteSync(recursive: true);
        }
        bench.createSync(recursive: true);
        final BenchResult r = await runBenchmark(
          kind: kind,
          noteCount: n,
          work: bench,
        );
        log('bench $r');
        expectThat(
          r.mergeCases['localOnly'] == 50 && r.mergeCases['remoteOnly'] == 50,
          'bench ${kind.name} $n: merge input as expected',
        );
        bench.deleteSync(recursive: true);
      }
    }
  }

  // 4. The private test repository, when secrets were provided.
  // Android only: the external files folder does not exist on Windows.
  final Directory? external = Platform.isAndroid
      ? await getExternalStorageDirectory()
      : null;
  final File secretsFile = File(p.join(external?.path ?? '', 'm5.secrets'));
  final SpikeSecrets secrets = SpikeSecrets.load(file: secretsFile);
  if (secretsFile.existsSync()) {
    secretsFile.deleteSync();
  }
  log('secrets: $secrets');
  if (!secrets.hasRepository) {
    log('private checks: not run (no m5.secrets)');
    return;
  }
  final String user = secrets['PLUMO_M5_USER'] ?? 'x-access-token';
  for (final MapEntry<String, MakeBackend> b in remotes.entries) {
    final Directory dir = Directory(p.join(work.path, '${b.key}-private'))
      ..createSync();
    final List<Check> checks = await runPrivateChecks(
      backendName: '${b.key}-arm64',
      make: b.value,
      secrets: secrets,
      work: dir,
      cleanup: Git2dartRemote(
        (_) => (user: user, secret: secrets['PLUMO_M5_TOKEN']!),
        Redactor(secrets.secretValues),
      ),
    );
    for (final Check c in checks) {
      expectThat(c.passed, '${b.key} private: ${c.name} (${c.detail})');
    }
  }
}
