import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/data/git/libgit2_probe.dart';

/// Runs on every CI platform, Ubuntu included, and is never skipped: the
/// CI job checks its output line to prove libgit2 loaded and ran there,
/// not only that its binaries were packaged (M6, slice 1).
void main() {
  test('the pinned libgit2 loads and creates a bare repository', () {
    final Directory scratch = Directory.systemTemp.createTempSync('plumo_');
    addTearDown(() => scratch.deleteSync(recursive: true));

    final Libgit2Probe probe = probeLibgit2(scratch);

    expect(probe.version, pinnedLibgit2Version);
    expect(probe.bareRepository, isTrue);
    // The CI step looks for this line.
    // ignore: avoid_print
    print('PLUMO_LIBGIT2_PROBE ${Platform.operatingSystem} $probe');
  });
}
