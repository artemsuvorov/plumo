import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_registry.dart';

void main() {
  late Directory temp;
  late File file;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('plumo_registry_');
    file = File(p.join(temp.path, 'nested', 'vault_registry.json'));
  });

  tearDown(() => temp.delete(recursive: true));

  const List<Vault> vaults = <Vault>[
    Vault(
      id: VaultId('0001'),
      name: 'Personal',
      location: AppVaultLocation('Personal'),
    ),
    Vault(
      id: VaultId('0002'),
      name: 'Work — проекты',
      location: ExternalVaultLocation(r'D:\Notes\Work'),
    ),
  ];

  test('a missing file means no vaults', () async {
    expect(await JsonVaultRegistry(file).load(), isEmpty);
  });

  test('saves and loads vaults, creating the folder', () async {
    await JsonVaultRegistry(file).save(vaults);
    expect(await JsonVaultRegistry(file).load(), vaults);
  });

  test('saving replaces the previous list', () async {
    final JsonVaultRegistry registry = JsonVaultRegistry(file);
    await registry.save(vaults);
    await registry.save(vaults.sublist(1));
    expect(await registry.load(), vaults.sublist(1));
  });

  test('remembers when a vault was last opened', () async {
    final DateTime opened = DateTime.utc(2026, 11, 15, 9, 30, 12, 345);
    final List<Vault> withTime = <Vault>[vaults[0].openedAt(opened), vaults[1]];

    await JsonVaultRegistry(file).save(withTime);
    final List<Vault> loaded = await JsonVaultRegistry(file).load();

    expect(loaded, withTime);
    expect(loaded[0].lastOpened, opened);
    expect(loaded[0].lastOpened!.isUtc, isTrue);
    expect(loaded[1].lastOpened, isNull);
  });

  test('reads a file written before last-opened times existed', () async {
    await file.parent.create(recursive: true);
    await file.writeAsString(
      '{"version": 1, "vaults": [{"id": "0001", "name": "Personal", '
      '"location": {"type": "app", "folder": "Personal"}}]}',
    );

    expect(await JsonVaultRegistry(file).load(), <Vault>[vaults[0]]);
  });

  final Map<String, String> unreadable = <String, String>{
    'not JSON': '{ broken',
    'wrong shape': '[1, 2, 3]',
    'missing field': '{"version": 1, "vaults": [{"id": "x"}]}',
    'unknown location type':
        '{"version": 1, "vaults": [{"id": "x", "name": "n", '
        '"location": {"type": "cloud"}}]}',
    'newer format': '{"version": 99, "vaults": []}',
    'invalid last-opened time':
        '{"version": 1, "vaults": [{"id": "x", "name": "n", '
        '"location": {"type": "app", "folder": "n"}, '
        '"lastOpened": "yesterday"}]}',
  };
  unreadable.forEach((String label, String content) {
    test('reports $label as unreadable and leaves the file alone', () async {
      await file.parent.create(recursive: true);
      await file.writeAsString(content);

      await expectLater(
        JsonVaultRegistry(file).load(),
        throwsA(isA<RegistryUnreadable>()),
      );
      expect(await file.readAsString(), content);
    });
  });
}
