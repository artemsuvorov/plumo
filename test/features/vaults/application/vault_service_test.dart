import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/data/local_vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_registry.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

/// Real registry and folders in a temp directory laid out like the app's:
/// `documents/Plumo/<vault>` and `support/vault_registry.json`.
class _AppDirs {
  _AppDirs(this.temp);

  final Directory temp;

  String get vaultsHome => p.join(temp.path, 'documents', 'Plumo');
  File get registryFile =>
      File(p.join(temp.path, 'support', 'vault_registry.json'));

  /// A fresh service over the same directories, like a restarted app.
  VaultService service() => VaultService(
    registry: JsonVaultRegistry(registryFile),
    locations: LocalVaultLocations(vaultsHome),
    now: () => now,
  );

  /// The time the services created by [service] see.
  DateTime now = DateTime.utc(2026, 11, 15, 8);

  Future<Directory> externalFolder(String name) =>
      Directory(p.join(temp.path, 'external', name)).create(recursive: true);
}

void main() {
  late _AppDirs dirs;
  late VaultService service;

  setUp(() async {
    dirs = _AppDirs(await Directory.systemTemp.createTemp('plumo_service_'));
    service = dirs.service();
  });

  tearDown(() => dirs.temp.delete(recursive: true));

  test('starts with no vaults', () async {
    expect(await service.listVaults(), isEmpty);
  });

  test('creates a vault folder under the vaults home and lists it', () async {
    final Vault vault = await service.createVault('  Personal ');

    expect(vault.name, 'Personal');
    expect(vault.location, const AppVaultLocation('Personal'));
    expect(Directory(p.join(dirs.vaultsHome, 'Personal')).existsSync(), isTrue);

    final List<VaultSummary> listed = await service.listVaults();
    expect(listed.single.vault, vault);
    expect(listed.single.available, isTrue);
    expect(listed.single.locationLabel, p.join(dirs.vaultsHome, 'Personal'));
  });

  test('a removed vault keeps its files, and its folder can be put back '
      'as it is (owner, 2026-11-30)', () async {
    final Vault vault = await service.createVault('Journal');
    File(p.join(dirs.vaultsHome, 'Journal', 'Plan.md'))
        .writeAsStringSync('mine\n');
    expect(await service.unlistedAppFolder('Journal'), isNull);

    await service.removeVault(vault.id);
    expect(
      File(p.join(dirs.vaultsHome, 'Journal', 'Plan.md')).readAsStringSync(),
      'mine\n',
      reason: 'removing never deletes files',
    );
    expect(await service.unlistedAppFolder('Journal'), isNotNull);
    // Found as the file system compares names: ignoring case on Windows
    // and macOS, exactly on Linux (CI).
    expect(
      await service.unlistedAppFolder('journal'),
      Platform.isWindows || Platform.isMacOS ? isNotNull : isNull,
    );
    expect(await service.unlistedAppFolder('Missing'), isNull);

    final Vault back = await service.registerAppFolder('Journal');
    expect(back.location, const AppVaultLocation('Journal'));
    expect(
      File(p.join(dirs.vaultsHome, 'Journal', 'Plan.md')).readAsStringSync(),
      'mine\n',
    );
    expect(await service.unlistedAppFolder('Journal'), isNull);
    expect(
      () => service.registerAppFolder('Journal'),
      throwsA(isA<VaultActionRejected>()),
    );
    expect(
      () => service.registerAppFolder('Missing'),
      throwsA(isA<VaultActionRejected>()),
    );
  });

  test('keeps app metadata out of the vault folder', () async {
    final Vault vault = await service.createVault('Personal');
    final SerializedVaultStorage storage = await service.openVault(vault.id);
    expect(await storage.list(VaultPath.root), isEmpty);
    expect(dirs.registryFile.existsSync(), isTrue);
  });

  test('vaults survive a restart', () async {
    final Vault created = await service.createVault('Personal');
    final Directory work = await dirs.externalFolder('Work');
    final Vault added = await service.addExistingFolder(work.path);

    final List<VaultSummary> afterRestart = await dirs.service().listVaults();
    expect(afterRestart.map((VaultSummary s) => s.vault), <Vault>[
      created,
      added,
    ]);
  });

  test('rejects invalid names and taken folder names', () async {
    for (final String name in <String>['', '   ', 'a/b', '..', 'CON', 'x?']) {
      await expectLater(
        service.createVault(name),
        throwsA(isA<VaultActionRejected>()),
        reason: name,
      );
    }
    await service.createVault('Personal');
    await expectLater(
      service.createVault('Personal'),
      throwsA(isA<VaultActionRejected>()),
    );
    expect(await service.listVaults(), hasLength(1));
  });

  test('registers an existing folder without changing it', () async {
    final Directory work = await dirs.externalFolder('Work');
    await File(p.join(work.path, 'note.md')).writeAsString('keep me');

    final Vault vault = await service.addExistingFolder(work.path);

    expect(vault.name, 'Work');
    expect(vault.location, ExternalVaultLocation(work.path));
    final SerializedVaultStorage storage = await service.openVault(vault.id);
    expect(await storage.readText(VaultPath.parse('note.md')), 'keep me');
    expect(
      work.listSync().map((FileSystemEntity e) => p.basename(e.path)),
      <String>['note.md'],
    );
  });

  test('refuses folders that overlap a registered vault', () async {
    final Directory work = await dirs.externalFolder('Work');
    final Directory inner = await Directory(p.join(work.path, 'Inner'))
        .create();
    await service.addExistingFolder(work.path);
    final Vault app = await service.createVault('Personal');

    for (final String path in <String>[
      work.path,
      inner.path,
      p.dirname(work.path),
      p.join(dirs.vaultsHome, 'Personal'),
    ]) {
      await expectLater(
        service.addExistingFolder(path),
        throwsA(isA<VaultActionRejected>()),
        reason: path,
      );
    }
    expect((await service.listVaults()).last.vault, app);
  });

  test('refuses a folder that does not exist', () async {
    await expectLater(
      service.addExistingFolder(p.join(dirs.temp.path, 'missing')),
      throwsA(isA<VaultActionRejected>()),
    );
    expect(await service.listVaults(), isEmpty);
  });

  test('a vault whose folder disappeared is listed as unavailable', () async {
    final Directory work = await dirs.externalFolder('Work');
    final Vault vault = await service.addExistingFolder(work.path);
    await work.delete(recursive: true);

    final VaultSummary summary = (await service.listVaults()).single;
    expect(summary.vault, vault);
    expect(summary.available, isFalse);
    await expectLater(
      service.openVault(vault.id),
      throwsA(isA<VaultUnavailable>()),
    );
  });

  test('removing a vault forgets it but keeps its files', () async {
    final Vault vault = await service.createVault('Personal');
    final SerializedVaultStorage storage = await service.openVault(vault.id);
    await storage.writeText(VaultPath.parse('a.md'), 'a');

    await service.removeVault(vault.id);

    expect(await service.listVaults(), isEmpty);
    expect(
      File(p.join(dirs.vaultsHome, 'Personal', 'a.md')).readAsStringSync(),
      'a',
    );
    await expectLater(
      service.openVault(vault.id),
      throwsA(isA<VaultActionRejected>()),
    );
  });

  test('removing a vault deletes the app data kept about it', () async {
    final List<VaultId> forgotten = <VaultId>[];
    final VaultService withData = VaultService(
      registry: JsonVaultRegistry(dirs.registryFile),
      locations: LocalVaultLocations(dirs.vaultsHome),
      forgetAppData: (VaultId id) async => forgotten.add(id),
    );
    final Vault vault = await withData.createVault('Personal');

    await withData.removeVault(vault.id);

    expect(forgotten, <VaultId>[vault.id]);
  });

  test('a vault whose app data must be kept is not removed', () async {
    bool blocked = true;
    final VaultService guarded = VaultService(
      registry: JsonVaultRegistry(dirs.registryFile),
      locations: LocalVaultLocations(dirs.vaultsHome),
      removalBlocker: (VaultId id) async =>
          blocked ? 'A link update is not dismissed.' : null,
    );
    final Vault vault = await guarded.createVault('Personal');

    await expectLater(
      guarded.removeVault(vault.id),
      throwsA(
        isA<VaultActionRejected>().having(
          (VaultActionRejected r) => r.message,
          'message',
          'A link update is not dismissed.',
        ),
      ),
    );
    expect(await guarded.listVaults(), hasLength(1));

    blocked = false;
    await guarded.removeVault(vault.id);
    expect(await guarded.listVaults(), isEmpty);
  });

  test('a vault is removed even when its app data cannot be deleted', () async {
    final VaultService failing = VaultService(
      registry: JsonVaultRegistry(dirs.registryFile),
      locations: LocalVaultLocations(dirs.vaultsHome),
      forgetAppData: (VaultId id) async =>
          throw const FileSystemException('in use'),
    );
    final Vault vault = await failing.createVault('Personal');

    await expectLater(
      failing.removeVault(vault.id),
      throwsA(isA<VaultActionRejected>()),
    );
    expect(await failing.listVaults(), isEmpty);
  });

  test('each vault has one storage, so writes share one queue', () async {
    final Vault vault = await service.createVault('Personal');
    expect(
      identical(
        await service.openVault(vault.id),
        await service.openVault(vault.id),
      ),
      isTrue,
    );
  });

  test('an unreadable registry is reported and never overwritten', () async {
    await dirs.registryFile.parent.create(recursive: true);
    await dirs.registryFile.writeAsString('{ broken');

    await expectLater(service.listVaults(), throwsA(isA<RegistryUnreadable>()));
    await expectLater(
      service.createVault('Personal'),
      throwsA(isA<RegistryUnreadable>()),
    );
    expect(dirs.registryFile.readAsStringSync(), '{ broken');
    expect(
      Directory(p.join(dirs.vaultsHome, 'Personal')).existsSync(),
      isFalse,
    );
  });

  group('recent vaults', () {
    Future<List<String>> listedNames() async => (await service.listVaults())
        .map((VaultSummary s) => s.vault.name)
        .toList();

    test('never-opened vaults stay in registration order', () async {
      await service.createVault('B');
      await service.createVault('A');
      await service.createVault('C');
      expect(await listedNames(), <String>['B', 'A', 'C']);
    });

    test('the most recently opened vault is listed first', () async {
      final Vault a = await service.createVault('A');
      await service.createVault('B');
      final Vault c = await service.createVault('C');

      await service.openVault(c.id);
      expect(await listedNames(), <String>['C', 'A', 'B']);

      dirs.now = dirs.now.add(const Duration(minutes: 5));
      await service.openVault(a.id);
      expect(await listedNames(), <String>['A', 'C', 'B']);

      dirs.now = dirs.now.add(const Duration(minutes: 5));
      await service.openVault(c.id);
      expect(await listedNames(), <String>['C', 'A', 'B']);
    });

    test('the order survives a restart', () async {
      await service.createVault('A');
      final Vault b = await service.createVault('B');
      await service.openVault(b.id);

      final List<VaultSummary> afterRestart = await dirs.service().listVaults();

      expect(afterRestart.first.vault.name, 'B');
      expect(afterRestart.first.vault.lastOpened, dirs.now);
    });

    test('a vault that could not be opened does not count as opened', () async {
      await service.createVault('A');
      final Directory work = await dirs.externalFolder('Work');
      final Vault added = await service.addExistingFolder(work.path);
      await work.delete(recursive: true);

      await expectLater(
        service.openVault(added.id),
        throwsA(isA<VaultUnavailable>()),
      );

      expect(await listedNames(), <String>['A', 'Work']);
      expect((await service.listVaults()).last.vault.lastOpened, isNull);
    });
  });
}
