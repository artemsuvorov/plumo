import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/sync/data/git/android_ca_bundle.dart';
import 'package:plumo/features/sync/data/git/git_worker.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

/// libgit2's TLS roots as the app sets them up (ADR-014, section 7): on
/// Android the CA bundle shipped in git2dart_binaries, on Windows the
/// operating system's store. Verification stays on in both.
///
/// The second test reaches a public host, so it runs only when asked:
/// `--dart-define=PLUMO_PUBLIC_TLS=true`. It sends no credentials and
/// fetches a branch that does not exist, so nothing is downloaded but the
/// remote's list of branches.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android: the CA bundle is the one git2dart_binaries ships', (
    _,
  ) async {
    final String? bundle = await androidCaBundle();
    if (!Platform.isAndroid) {
      expect(bundle, isNull);
      return;
    }
    final String pem = File(bundle!).readAsStringSync();
    final int roots = RegExp('BEGIN CERTIFICATE').allMatches(pem).length;
    // ignore: avoid_print
    print('PLUMO_TLS_ROOTS ${Platform.operatingSystem} $roots');
    expect(roots, greaterThan(100));
  });

  testWidgets(
    'a public HTTPS remote is trusted with the roots the app sets up',
    (_) async {
      final Directory root = (await getTemporaryDirectory()).createTempSync(
        'plumo_tls_',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final String vault = p.join(root.path, 'vault');
      Directory(vault).createSync();
      final GitWorker w = await GitWorker.open(
        GitRepositoryLocation(
          gitDir: p.join(root.path, 'sync', 'tls.git'),
          vaultRoot: vault,
          target: 'vaults/plumo-tls-probe',
        ),
        create: true,
        caBundle: await androidCaBundle(),
      );
      addTearDown(w.close);
      await w.setRemote('https://github.com/libgit2/libgit2.git');

      final FetchOutcome o = await w.fetch('vaults/plumo-tls-probe');

      // ignore: avoid_print
      print('PLUMO_TLS_PUBLIC ${Platform.operatingSystem} $o');
      expect(o, isA<Fetched>(), reason: '$o');
    },
    skip: !const bool.fromEnvironment('PLUMO_PUBLIC_TLS'),
  );
}
