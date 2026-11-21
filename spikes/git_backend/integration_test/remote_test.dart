// M5 slice 4 on a device: TLS and remote operations of both candidates on
// Android, with verification on. The physical arm64 run is mandatory for
// the slice.
//
// Public checks (anonymous clone; badssl.com certificates refused) always
// run. The private-repository checks run when the test secrets were placed
// in the app's private files folder as `m5.secrets` (KEY=value lines, as in
// .secrets.local); see README.md. They are read from there and never
// printed, and the file is deleted when the test ends.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_backend/remote_backends.dart';
import 'package:git_backend/remote_scenarios.dart';
import 'package:git_backend/secrets.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const String publicRepo = 'https://github.com/octocat/Hello-World.git';

void log(Object message) {
  // ignore: avoid_print
  print('PLUMO_M5_DEVICE $message');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory work;
  late SpikeSecrets secrets;

  setUpAll(() async {
    // On Android this installs git2dart's bundled CA bundle for libgit2.
    await g2.PlatformSpecific.initialize();
    work = Directory(p.join((await getTemporaryDirectory()).path, 'm5_remote'));
    if (work.existsSync()) {
      work.deleteSync(recursive: true);
    }
    work.createSync(recursive: true);
    final File file = File(
      p.join((await getApplicationSupportDirectory()).path, 'm5.secrets'),
    );
    secrets = SpikeSecrets.load(file: file);
    if (file.existsSync()) {
      file.deleteSync();
    }
    log('abi ${Platform.version}; secrets: $secrets');
  });

  final Map<String, MakeBackend> backends = <String, MakeBackend>{
    'git2dart': (CredentialProvider c, Redactor r, {String? proxy}) =>
        Git2dartRemote(c, r, proxy: proxy),
    'git_dart': (CredentialProvider c, Redactor r, {String? proxy}) =>
        GitDartRemote(c, r, proxy: proxy),
  };

  for (final MapEntry<String, MakeBackend> b in backends.entries) {
    testWidgets('${b.key}: TLS on a device', (WidgetTester tester) async {
      final RemoteBackend git = b.value((_) => null, Redactor(<String>[]));
      final RemoteOutcome ok = await git.clone(
        publicRepo,
        p.join(work.path, '${b.key}-hello'),
      );
      log('${b.key} public clone: $ok');
      expect(ok, isA<Succeeded>());
      for (final String host in <String>[
        'expired.badssl.com',
        'self-signed.badssl.com',
        'wrong.host.badssl.com',
        'untrusted-root.badssl.com',
      ]) {
        final RemoteOutcome bad = await git.clone(
          'https://$host/repo.git',
          p.join(work.path, '${b.key}-$host'),
        );
        log('${b.key} $host: $bad');
        expect(bad, isA<Failed>());
        expect((bad as Failed).kind, FailureKind.tls);
      }
    });

    testWidgets('${b.key}: the private test repository', (
      WidgetTester tester,
    ) async {
      if (!secrets.hasRepository) {
        log('${b.key} private checks: not run, no m5.secrets on the device');
        return;
      }
      final String user = secrets['PLUMO_M5_USER'] ?? 'x-access-token';
      final Directory dir = Directory(p.join(work.path, '${b.key}-private'))
        ..createSync();
      final List<Check> checks = await runPrivateChecks(
        backendName: '${b.key}-android',
        make: b.value,
        secrets: secrets,
        work: dir,
        cleanup: Git2dartRemote(
          (_) => (user: user, secret: secrets['PLUMO_M5_TOKEN']!),
          Redactor(secrets.secretValues),
        ),
      );
      checks.forEach(log);
      expect(
        checks.where((Check c) => !c.passed).map((Check c) => '$c'),
        isEmpty,
      );
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}
