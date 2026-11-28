@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/data/git/libgit2_probe.dart';
import 'package:plumo/features/sync/data/git/loaded_libgit2.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';


/// Windows tests use Plumo's patched libgit2, as the app does
/// (native/libgit2-windows/README.md); without it, WinHTTP's stalls are
/// unbounded.
void main() {
  test('the loaded libgit2 is the patched build', () {
    probeLibgit2(Directory.systemTemp);

    expect(
      p.equals(
        loadedLibgit2Path()!,
        p.join(
          Directory.current.path,
          'native',
          'libgit2-windows',
          'libgit2.dll',
        ),
      ),
      isTrue,
      reason: loadedLibgit2Path(),
    );
  });

  test('the committed DLL is the recorded build', () {
    final String dir = p.join('native', 'libgit2-windows');
    final String recorded = File(p.join(dir, 'libgit2.dll.sha256'))
        .readAsStringSync()
        .substring(0, 64);
    // Computed by Windows itself, independent of this package's code.
    final ProcessResult r = Process.runSync('certutil', <String>[
      '-hashfile',
      p.join(dir, 'libgit2.dll'),
      'SHA256',
    ]);
    expect(
      (r.stdout as String).toLowerCase().replaceAll(' ', ''),
      contains(recorded),
    );
  });

  test('the hosted-sync gate allows the loaded patched build', () async {
    expect(await checkHostedTransport(), isA<HostedTransportAllowed>());
  });
}
