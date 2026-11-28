// Android's start (ADR-016, section 2): the app's support directory with
// its paths as they are, no bootstrap, marker, lock, setup, or move. Runs
// on every platform, so CI on Linux covers it; the Windows data root has
// its own tests, which run on Windows only.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/application/data_root_manager.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';

void main() {
  late Directory temp;
  late String support;
  late DataRootStartup android;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_android_');
    support = p.join(temp.path, 'files');
    android = DataRootStartup.android(supportDirectory: () async => support);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Matcher readyAsBefore() => isA<StartupReady>()
      .having((StartupReady r) => r.root, 'root', support)
      .having((StartupReady r) => r.layout, 'layout', AreaLayout.legacy)
      .having((StartupReady r) => r.instance, 'locks', isNull)
      .having((StartupReady r) => r.notice, 'notice', isNull)
      .having((StartupReady r) => r.problem, 'problem', isNull);

  test('keeps its support directory and creates nothing', () async {
    Directory(support).createSync();
    File(p.join(support, 'vault_registry.json')).writeAsStringSync('{}');
    expect(await android.run(), readyAsBefore());
    expect(
      Directory(support).listSync().map((e) => p.basename(e.path)),
      <String>['vault_registry.json'],
    );
  });

  test('offers no setup: every setup choice just starts as before', () async {
    for (final Future<StartupState> Function() step
        in <Future<StartupState> Function()>[
          android.run,
          android.setUpNewRoot,
          () => android.useExistingRoot(temp.path),
          android.moveLegacyData,
          android.useLegacyForNow,
        ]) {
      expect(await step(), readyAsBefore());
    }
    expect(Directory(support).existsSync(), isFalse);
  });

  test('has no moves: verification, location changes, and cleanup do '
      'nothing', () async {
    expect(await android.finishVerification(passed: true), readyAsBefore());
    expect(
      (await android.checkNewLocation(p.join(temp.path, 'elsewhere')))?.kind,
      SetupProblemKind.moveFailed,
    );
    expect(
      await android.changeLocation(
        p.join(temp.path, 'elsewhere'),
        areas: DataRootManager(const <DataArea>[]),
      ),
      readyAsBefore(),
    );
    expect(await android.retryCleanup(), CleanupAttempt.notNeeded);
    expect(Directory(p.join(temp.path, 'elsewhere')).existsSync(), isFalse);
    expect(Directory(support).existsSync(), isFalse);
  });
}
