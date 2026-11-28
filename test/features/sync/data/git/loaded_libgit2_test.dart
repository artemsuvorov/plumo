import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/data/git/loaded_libgit2.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';

/// The hosted-sync gate on Windows (M7, slice 1; ADR-014, section 8): a
/// compatibility check of the loaded libgit2, not a security boundary.
void main() {
  test('the gate expects the recorded build', () {
    final String recorded = File(
      p.join('native', 'libgit2-windows', 'libgit2.dll.sha256'),
    ).readAsStringSync().substring(0, 64);
    expect(plumoWindowsLibgit2Sha256, recorded);
  });

  test('the recorded build is allowed, whatever the case of the hash', () {
    expect(
      hostedTransportFor(
        path: r'C:\Plumo\libgit2.dll',
        sha256Hex: plumoWindowsLibgit2Sha256.toUpperCase(),
      ),
      isA<HostedTransportAllowed>(),
    );
  });

  test('another build is refused, with a reason for the user', () {
    final HostedTransport gate = hostedTransportFor(
      path: r'C:\Plumo\libgit2.dll',
      sha256Hex: '0' * 64,
    );
    expect(gate, isA<HostedTransportRefused>());
    expect(gate.allowed, isFalse);
    expect((gate as HostedTransportRefused).reason, contains('GitHub'));
  });

  test('no loaded module, or an unreadable one, is refused', () {
    expect(
      hostedTransportFor(path: null, sha256Hex: null),
      isA<HostedTransportRefused>(),
    );
    expect(
      hostedTransportFor(path: r'C:\Plumo\libgit2.dll', sha256Hex: null),
      isA<HostedTransportRefused>(),
    );
  });

  test(
    'other platforms are allowed without a check',
    () async {
      expect(await checkHostedTransport(), isA<HostedTransportAllowed>());
    },
    skip: Platform.isWindows ? 'Windows checks the loaded build' : false,
  );
}
