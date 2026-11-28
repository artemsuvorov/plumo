import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/sync/data/git/libgit2_probe.dart';

/// The bundled libgit2 loads in Plumo's own build on the real platform:
/// from the APK's native libraries on Android, and from the DLLs beside
/// the executable on Windows (ADR-014, section 8; M6, slice 1).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the pinned libgit2 loads in the app', (_) async {
    final Directory scratch = await getTemporaryDirectory();

    final Libgit2Probe probe = probeLibgit2(scratch);

    expect(probe.version, pinnedLibgit2Version);
    expect(probe.bareRepository, isTrue);
    // ignore: avoid_print
    print('PLUMO_LIBGIT2_PROBE ${Platform.operatingSystem} $probe');
  });
}
