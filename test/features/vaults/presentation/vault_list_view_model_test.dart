import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/presentation/vault_list_view_model.dart';

import '../../../support/vault_fakes.dart';

class _FixedCatalog implements NoteCatalog {
  @override
  Future<List<VaultPath>> notes() async => <VaultPath>[VaultPath.parse('x.md')];
}

void main() {
  test(
    'an opened vault lists its notes through the catalog it is given',
    () async {
      final ({
        VaultService service,
        InMemoryVaultRegistry registry,
        FakeVaultLocations locations,
      })
      fakes = fakeVaultService();
      final Vault vault = await fakes.service.createVault('Work');
      final List<String> roots = <String>[];
      final VaultListViewModel model = VaultListViewModel(
        fakes.service,
        openCatalog:
            (Vault v, String rootPath, SerializedVaultStorage s) async {
              roots.add(rootPath);
              return _FixedCatalog();
            },
      );

      final NoteService notes = (await model.openVault(
        vault.id,
      ) as VaultActionDone<NoteService>).value;

      expect(await notes.catalog.notes(), <VaultPath>[VaultPath.parse('x.md')]);
      expect(roots, <String>[
        fakes.service.describeEntry(vault, VaultPath.root),
      ]);
      // Opened once per vault.
      await model.openVault(vault.id);
      expect(roots, hasLength(1));
    },
  );

  test(
    'a vault whose index cannot start still opens, walking its folders',
    () async {
      final ({
        VaultService service,
        InMemoryVaultRegistry registry,
        FakeVaultLocations locations,
      })
      fakes = fakeVaultService();
      final Vault vault = await fakes.service.createVault('Work');
      fakes.locations.folder(vault.location).addFile('a.md');
      final VaultListViewModel model = VaultListViewModel(
        fakes.service,
        openCatalog: (Vault v, String rootPath, SerializedVaultStorage s) =>
            throw Exception('no isolate'),
      );

      final VaultActionResult<NoteService> opened = await model.openVault(
        vault.id,
      );

      final NoteService notes = (opened as VaultActionDone<NoteService>).value;
      expect(notes.catalog, isA<WalkingNoteCatalog>());
      expect(await notes.catalog.notes(), <VaultPath>[VaultPath.parse('a.md')]);
    },
  );
}
