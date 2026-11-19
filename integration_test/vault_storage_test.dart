import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/data/local_vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../test/support/vault_storage_contract.dart';

/// Runs on the real platform (Windows desktop, Android device/emulator).
///
/// On Android the vault folders live in the app documents directory, the
/// same app-private location real vaults use (ADR-007). On desktop a temp
/// folder is used so the user's Documents folder is not touched.
Future<Directory> _platformBase() async {
  if (Platform.isAndroid) {
    return getApplicationDocumentsDirectory();
  }
  return Directory.systemTemp;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('storage contract on ${Platform.operatingSystem}', () {
    vaultStorageContract(
      () async => LocalVaultStorageFixture.create(await _platformBase()),
    );
  });

  // As the index isolate reads the vault.
  group('blocking storage contract on ${Platform.operatingSystem}', () {
    vaultStorageContract(
      () async => LocalVaultStorageFixture.create(
        await _platformBase(),
        blocking: true,
      ),
    );
  });

  group('vault registry on ${Platform.operatingSystem}', () {
    late Directory documents;
    late Directory support;

    setUp(() async {
      documents = await (await _platformBase()).createTemp('plumo_it_docs_');
      support =
          await (Platform.isAndroid
                  ? await getApplicationSupportDirectory()
                  : Directory.systemTemp)
              .createTemp('plumo_it_support_');
    });

    tearDown(() async {
      await documents.delete(recursive: true);
      await support.delete(recursive: true);
    });

    VaultService newService() => VaultService(
      registry: JsonVaultRegistry(
        File(p.join(support.path, 'vault_registry.json')),
      ),
      locations: LocalVaultLocations(p.join(documents.path, 'Plumo')),
    );

    test('a vault and its notes are found again by a new service', () async {
      final VaultService first = newService();
      final Vault vault = await first.createVault('Personal');
      await (await first.openVault(vault.id))
          .writeText(VaultPath.parse('Hello.md'), '# Hello\n');

      final VaultService restarted = newService();
      final List<VaultSummary> listed = await restarted.listVaults();
      // Not the whole vault: opening it above recorded a last-opened time.
      expect(listed.single.vault.id, vault.id);
      expect(listed.single.vault.name, vault.name);
      expect(listed.single.vault.location, vault.location);
      expect(listed.single.available, isTrue);
      expect(
        await (await restarted.openVault(vault.id))
            .readText(VaultPath.parse('Hello.md')),
        '# Hello\n',
      );
    });

    test('registry and vault folders stay apart', () async {
      final VaultService service = newService();
      await service.createVault('Personal');
      expect(
        Directory(p.join(documents.path, 'Plumo', 'Personal')).listSync(),
        isEmpty,
      );
      expect(
        File(p.join(support.path, 'vault_registry.json')).existsSync(),
        isTrue,
      );
    });

    test('a deleted vault folder is unavailable, not empty', () async {
      final VaultService service = newService();
      final Vault vault = await service.createVault('Personal');
      await Directory(p.join(documents.path, 'Plumo', 'Personal'))
          .delete(recursive: true);

      final VaultSummary summary = (await newService().listVaults()).single;
      expect(summary.vault, vault);
      expect(summary.available, isFalse);
    });
  });
}
