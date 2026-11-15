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

  final Map<String, String> unreadable = <String, String>{
    'not JSON': '{ broken',
    'wrong shape': '[1, 2, 3]',
    'missing field': '{"version": 1, "vaults": [{"id": "x"}]}',
    'unknown location type':
        '{"version": 1, "vaults": [{"id": "x", "name": "n", '
        '"location": {"type": "cloud"}}]}',
    'newer format': '{"version": 99, "vaults": []}',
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
