import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/vaults/data/local_vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

void main() {
  late Directory home;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('plumo_locations_');
  });

  tearDown(() => home.delete(recursive: true));

  const AppVaultLocation work = AppVaultLocation('Work');

  group('describeEntry', () {
    test('is the full system path of an entry', () {
      final LocalVaultLocations locations = LocalVaultLocations(home.path);

      expect(
        locations.describeEntry(work, VaultPath.parse('Projects/plan.md')),
        p.join(home.path, 'Work', 'Projects', 'plan.md'),
      );
      expect(
        locations.describeEntry(work, VaultPath.root),
        p.join(home.path, 'Work'),
      );
    });
  });

  group('reveal', () {
    test(
      'hands the full path of an existing entry to the file manager',
      () async {
        final List<String> shown = <String>[];
        final LocalVaultLocations locations = LocalVaultLocations(
          home.path,
          fileManager: (String path) async => shown.add(path),
        );
        await locations.createAppFolder('Work');
        File(p.join(home.path, 'Work', 'a.md')).writeAsStringSync('a');

        expect(locations.canReveal, isTrue);
        await locations.reveal(work, VaultPath.parse('a.md'));

        expect(shown, <String>[p.join(home.path, 'Work', 'a.md')]);
      },
    );

    test('an entry that is gone is not handed over', () async {
      final List<String> shown = <String>[];
      final LocalVaultLocations locations = LocalVaultLocations(
        home.path,
        fileManager: (String path) async => shown.add(path),
      );
      await locations.createAppFolder('Work');

      await expectLater(
        locations.reveal(work, VaultPath.parse('gone.md')),
        throwsA(isA<RevealFailed>()),
      );
      expect(shown, isEmpty);
    });

    test('a file manager that cannot start is reported', () async {
      final LocalVaultLocations locations = LocalVaultLocations(
        home.path,
        fileManager: (String path) async =>
            throw const ProcessException('explorer.exe', <String>[]),
      );
      await locations.createAppFolder('Work');

      await expectLater(
        locations.reveal(work, VaultPath.root),
        throwsA(isA<RevealFailed>()),
      );
    });

    test('without a file manager nothing can be revealed', () async {
      final LocalVaultLocations locations = LocalVaultLocations(home.path);

      expect(locations.canReveal, isFalse);
      await expectLater(
        locations.reveal(work, VaultPath.root),
        throwsA(isA<RevealFailed>()),
      );
    });
  });
}
