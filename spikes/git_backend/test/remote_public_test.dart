// M5 slice 4, the part that needs no account: TLS and failure handling of
// both candidates against public HTTPS endpoints, with TLS verification on.
//
//   - a tiny public GitHub repository, cloned anonymously (TLS succeeds);
//   - badssl.com hosts with an expired, self-signed, wrong-host, and
//     untrusted-root certificate (TLS must fail);
//   - a host that does not exist (network failure);
//   - a push to the public repository with a made-up token (refused, and
//     the token never appears in the outcome).
//
// Runs only with PLUMO_M5_NETWORK=1, so the offline suite stays offline.
// No personal data is sent; the made-up token is not anyone's.

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/cutting_proxy.dart';
import 'package:git_backend/remote_backends.dart';
import 'package:git_backend/secrets.dart';
import 'package:path/path.dart' as p;

const String publicRepo = 'https://github.com/octocat/Hello-World.git';

String fakeToken() {
  final Random r = Random.secure();
  const String chars =
      'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  return 'github_pat_${List<String>.generate(70, (_) => chars[r.nextInt(chars.length)]).join()}';
}

void main() {
  final bool enabled = Platform.environment['PLUMO_M5_NETWORK'] == '1';
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('plumo_m5_net_'));
  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException {
      // A library may still hold a handle on Windows.
    }
  });

  final Map<String, RemoteBackend Function(CredentialProvider, Redactor)>
  backends = <String, RemoteBackend Function(CredentialProvider, Redactor)>{
    'git2dart': (CredentialProvider c, Redactor r) => Git2dartRemote(c, r),
    'git_dart': (CredentialProvider c, Redactor r) => GitDartRemote(c, r),
  };

  for (final MapEntry<
        String,
        RemoteBackend Function(CredentialProvider, Redactor)
      >
      b
      in backends.entries) {
    group(b.key, () {
      test('anonymous HTTPS clone of a public repository', () async {
        final RemoteBackend git = b.value((_) => null, Redactor(<String>[]));
        final String dir = p.join(temp.path, 'hello');
        final RemoteOutcome out = await git.clone(publicRepo, dir);
        // ignore: avoid_print
        print('PLUMO_M5_NET ${b.key} clone public: $out');
        expect(out, isA<Succeeded>());
        expect(File(p.join(dir, 'README')).existsSync(), isTrue);
      }, skip: !enabled);

      for (final String host in <String>[
        'expired.badssl.com',
        'self-signed.badssl.com',
        'wrong.host.badssl.com',
        'untrusted-root.badssl.com',
      ]) {
        test('TLS refuses $host', () async {
          final RemoteBackend git = b.value((_) => null, Redactor(<String>[]));
          final RemoteOutcome out = await git.clone(
            'https://$host/repo.git',
            p.join(temp.path, host),
          );
          // ignore: avoid_print
          print('PLUMO_M5_NET ${b.key} $host: $out');
          expect(out, isA<Failed>());
          expect((out as Failed).kind, FailureKind.tls);
        }, skip: !enabled);
      }

      test('a host that does not exist is a network failure', () async {
        final RemoteBackend git = b.value((_) => null, Redactor(<String>[]));
        final RemoteOutcome out = await git.clone(
          'https://plumo-m5-no-such-host.invalid/repo.git',
          p.join(temp.path, 'none'),
        );
        // ignore: avoid_print
        print('PLUMO_M5_NET ${b.key} missing host: $out');
        expect(out, isA<Failed>());
        expect((out as Failed).kind, FailureKind.network);
      }, skip: !enabled);

      test(
        'fetch through the local proxy keeps TLS end to end, and a cut '
        'tunnel is a controlled failure',
        () async {
          final RemoteBackend git = b.value((_) => null, Redactor(<String>[]));
          final String dir = p.join(temp.path, 'hello');
          expect(await git.clone(publicRepo, dir), isA<Succeeded>());
          RemoteBackend via(String proxy) => b.key == 'git2dart'
              ? Git2dartRemote((_) => null, Redactor(<String>[]), proxy: proxy)
              : GitDartRemote((_) => null, Redactor(<String>[]), proxy: proxy);
          final CuttingProxy open = await CuttingProxy.start();
          final RemoteOutcome through = await via(open.url).fetch(dir);
          await open.close();
          // ignore: avoid_print
          print(
            'PLUMO_M5_NET ${b.key} fetch via proxy: $through '
            '(tunnels ${open.tunnels})',
          );
          expect(through, isA<Succeeded>());
          expect(open.tunnels, greaterThan(0));

          final CuttingProxy cutting = await CuttingProxy.start(
            cutAfterDownload: 64,
          );
          final RemoteOutcome cutOut = await via(cutting.url).fetch(dir);
          await cutting.close();
          // ignore: avoid_print
          print('PLUMO_M5_NET ${b.key} fetch via cutting proxy: $cutOut');
          expect(cutOut, isA<Failed>());
          // The repository still works afterwards.
          expect(await git.fetch(dir), isA<Succeeded>());
        },
        skip: !enabled,
        timeout: const Timeout(Duration(minutes: 3)),
      );

      test(
        'a made-up token is refused and never shows in the outcome',
        () async {
          final String token = fakeToken();
          final Redactor redactor = Redactor(<String>[token]);
          final List<String> asked = <String>[];
          // Anonymous for the clone; the made-up token only for the push.
          // (git_dart sends credentials with every request, even before the
          // server asks, so a token given for the clone is refused there.)
          bool pushing = false;
          final RemoteBackend git = b.value((String url) {
            asked.add(url);
            return pushing ? (user: 'x-access-token', secret: token) : null;
          }, redactor);
          final String dir = p.join(temp.path, 'hello');
          expect(await git.clone(publicRepo, dir), isA<Succeeded>());
          git.commitFile(dir, 'spike.txt', 'never pushed\n');
          pushing = true;
          const String branch = 'master';
          final RemoteOutcome out = await git.push(dir, branch);
          // ignore: avoid_print
          print('PLUMO_M5_NET ${b.key} push with made-up token: $out');
          expect(out, isA<Failed>());
          expect('$out', isNot(contains(token)));
          expect(asked, everyElement(isNot(contains('@'))));
          // Nothing about the credential was stored in the repository.
          for (final FileSystemEntity e in Directory(
            p.join(dir, '.git'),
          ).listSync(recursive: true)) {
            if (e is File && e.lengthSync() < 1 << 20) {
              expect(e.readAsBytesSync().length, isNonNegative);
              expect(
                String.fromCharCodes(e.readAsBytesSync()).contains(token),
                isFalse,
                reason: e.path,
              );
            }
          }
        },
        skip: !enabled,
        timeout: const Timeout(Duration(minutes: 3)),
      );
    });
  }
}
