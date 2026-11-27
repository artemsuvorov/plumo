import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/app/app_stores.dart';
import 'package:plumo/core/write_gate.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/links/application/link_offer_store.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/workspace/domain/workspace_snapshot.dart';

const VaultId _vault = VaultId('0123456789abcdef0123456789abcdef');

List<String> _tree(String root) => <String>[
  for (final FileSystemEntity e in Directory(root).listSync(recursive: true))
    if (e is File) p.relative(e.path, from: root).replaceAll(r'\', '/'),
]..sort();

Future<void> _write(AppStores stores) async {
  await stores.registry.save(<Vault>[
    const Vault(id: _vault, name: 'Garden', location: AppVaultLocation('G')),
  ]);
  await stores.settings.save(AppSettings.defaults);
  await stores.layouts.save(_vault, WorkspaceSnapshot.empty);
  await stores.linkOffers.save(_vault.value, <PendingRelocation>[
    PendingRelocation(
      id: 'o1',
      created: DateTime.utc(2026, 11, 28),
      relocation: Relocation(
        from: VaultPath.parse('a.md'),
        to: VaultPath.parse('b.md'),
        notesBefore: <VaultPath>[VaultPath.parse('a.md')],
      ),
    ),
  ]);
}

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('plumo_stores_'));
  tearDown(() => root.deleteSync(recursive: true));

  test('Android writes where it always has (regression)', () async {
    // The paths lib/main.dart used under app support before ADR-016.
    final AppStores stores = AppStores.over(root.path, AreaLayout.legacy);
    await _write(stores);
    expect(_tree(root.path), <String>[
      'link_offers/${_vault.value}.json',
      'settings.json',
      'vault_registry.json',
      'workspace/${_vault.value}.json',
    ]);
    expect(
      stores.indexes.folderOf(_vault).path,
      p.join(root.path, 'indexes', _vault.value),
    );
  });

  test('a Windows data root has one folder per area', () async {
    final AppStores stores = AppStores.over(root.path, AreaLayout.dataRoot);
    await _write(stores);
    expect(_tree(root.path), <String>[
      'links/offers/${_vault.value}.json',
      'settings/settings.json',
      'vaults/registry.json',
      'workspace/${_vault.value}.json',
    ]);
    expect(
      stores.indexes.folderOf(_vault).path,
      p.join(root.path, 'indexes', _vault.value),
    );
  });

  test('read-only stores refuse every write and start nothing', () async {
    await _write(AppStores.over(root.path, AreaLayout.dataRoot));
    final List<String> before = _tree(root.path);
    final AppStores stores = await AppStores.readOnly(
      root.path,
      AreaLayout.dataRoot,
    );
    final Matcher closed = throwsA(isA<StoreClosedForMove>());
    await expectLater(stores.registry.save(<Vault>[]), closed);
    await expectLater(stores.settings.save(AppSettings.defaults), closed);
    await expectLater(
      stores.layouts.save(_vault, WorkspaceSnapshot.empty),
      closed,
    );
    await expectLater(
      stores.linkOffers.save(_vault.value, <PendingRelocation>[]),
      closed,
    );
    await expectLater(stores.linkJournals.delete(_vault.value, 'x'), closed);
    final Directory vault = Directory(p.join(root.path, '..', 'v'))
      ..createSync(recursive: true);
    addTearDown(() => vault.deleteSync(recursive: true));
    await expectLater(
      stores.indexes.open(
        _vault,
        vault.path,
        SerializedVaultStorage(LocalVaultStorage(vault.path)),
      ),
      closed,
    );
    stores.indexes.sweep(<VaultId>{});
    stores.layouts.sweep(<VaultId>{});
    stores.linkOffers.sweep(<VaultId>{});
    await stores.indexes.reconcileAll();
    // Reading still works, and nothing was written.
    expect(await stores.registry.load(), hasLength(1));
    expect(_tree(root.path), before);
    expect((await stores.manager.validate(root.path)).allowsSwitch, isTrue);
  });
}
