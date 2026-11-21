// M5 slice 0: the spike reaches Plumo's own storage through the path
// dependency, so later slices can apply merged contents the way the app
// does (constraint 4 of the M5 plan in docs/09-milestones.md).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_change.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('plumo_m5_');
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test(
    'writes through Plumo storage keep bytes and report the change',
    () async {
      final SerializedVaultStorage storage = SerializedVaultStorage(
        LocalVaultStorage(root.path),
      );
      final List<VaultChange> changes = <VaultChange>[];
      storage.changes.listen(changes.add);
      final VaultPath note = VaultPath.parse('Заметка.md');
      // CRLF and a byte-order mark must survive untouched.
      final List<int> bytes = <int>[0xEF, 0xBB, 0xBF, ...'a\r\nb\n'.codeUnits];

      await storage.writeBytes(note, bytes);
      await pumpEventQueue();

      expect(await storage.readBytes(note), bytes);
      expect(changes.single, isA<FileWritten>());
    },
  );
}
