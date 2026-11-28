// The data root through the app's real startup gate, on the device: the
// startup protocol, the stores built only over a ready root, and, on
// Windows, setup and a change of data location with the real stores and
// the read-only verification phase. Every folder is temporary: the
// device's real app data and the user's profile are never used.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/app/app_stores.dart';
import 'package:plumo/app/data_location.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/app/startup_gate.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/domain/known_folders.dart';
import 'package:plumo/features/data_root/domain/volume_facts.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/data/local_vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

final class _Folders implements KnownFolders {
  _Folders(this.local, this.roaming);

  final String local;
  final String roaming;

  @override
  KnownFolderLookup lookup(KnownFolder folder) => KnownFolderFound(
    folder,
    folder == KnownFolder.localAppData ? local : roaming,
  );
}

final class _Volumes implements VolumeInspector {
  @override
  Future<VolumeFacts> inspect(String folder) async => const VolumeFacts(
    kind: DriveKind.fixed,
    fileSystem: 'NTFS',
    freeBytes: 1 << 40,
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late String documents;
  final List<DataRootStartup> started = <DataRootStartup>[];

  setUp(() async {
    // On Android, inside the app's own private storage, as real data is.
    final Directory base = Platform.isAndroid
        ? await getApplicationSupportDirectory()
        : Directory.systemTemp;
    temp = await base.createTemp('plumo_data_root_it_');
    documents = p.join(temp.path, 'Documents');
    Directory(documents).createSync();
  });

  tearDown(() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    for (int attempt = 0; ; attempt++) {
      try {
        temp.deleteSync(recursive: true);
        break;
      } on FileSystemException {
        if (attempt >= 20) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  });

  /// The app as `main.dart` builds it over a ready root, with the vault
  /// service at hand for the test.
  late VaultService service;
  late AppStores stores;
  late DataLocationHost host;
  Widget appOver(StartupReady ready, DataLocationHost h) {
    host = h;
    stores = AppStores.over(ready.root, ready.layout);
    service = VaultService(
      registry: stores.registry,
      locations: LocalVaultLocations(p.join(documents, 'Plumo')),
    );
    return PlumoApp(
      vaultService: service,
      settingsStore: stores.settings,
      layoutStore: stores.layouts,
      linkJournals: stores.linkJournals,
      linkOffers: stores.linkOffers,
      openCatalog: (Vault vault, String rootPath, storage) =>
          stores.indexes.open(vault.id, rootPath, storage),
      dataLocation: DataLocation(
        path: ready.root,
        pickFolder: () async => null,
        check: (String folder) => h.check(folder),
        change: (String folder) => h.change(folder, areas: stores.manager),
        cleanupPending: h.cleanupPending,
        cleanupResult: h.cleanupResult,
      ),
    );
  }

  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (int i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(finder, findsWidgets);
  }

  testWidgets('Android: the app opens over its support directory as before, '
      'and keeps its data across restarts', (tester) async {
    final String support = p.join(temp.path, 'support');
    Directory(support).createSync();
    Future<void> start() async {
      final DataRootStartup startup = DataRootStartup.android(
        supportDirectory: () async => support,
      );
      started.add(startup);
      await tester.pumpWidget(
        StartupGate(key: UniqueKey(), startup: startup, appFor: appOver),
      );
      await tester.pumpAndSettle();
    }

    await start();
    await service.createVault('Garden');
    await start();
    expect((await service.listVaults()).single.vault.name, 'Garden');
    // The paths it always had; nothing of a Windows data root.
    expect(File(p.join(support, 'vault_registry.json')).existsSync(), isTrue);
    for (final String record in <String>[
      'plumo-data.json',
      'plumo.lock',
      'migration.json',
      'bootstrap.json',
    ]) {
      expect(
        File(p.join(support, record)).existsSync(),
        isFalse,
        reason: record,
      );
    }
  }, skip: !Platform.isAndroid);

  testWidgets('Windows: setup, then a change of data location verified '
      'read-only, with the data intact', (tester) async {
    final String local = p.join(temp.path, 'Local');
    final String roaming = p.join(temp.path, 'Roaming');
    final String program = p.join(temp.path, 'Program');
    for (final String folder in <String>[local, roaming, program]) {
      Directory(folder).createSync();
    }
    final DataRootStartup startup = DataRootStartup.windows(
      knownFolders: _Folders(local, roaming),
      volumes: _Volumes(),
      programFolder: program,
    );
    started.add(startup);
    await tester.pumpWidget(StartupGate(startup: startup, appFor: appOver));
    await tester.pumpAndSettle();

    // A fresh installation: nothing is created until the user chooses.
    expect(find.text('Set up Plumo'), findsOne);
    final String first = p.join(local, 'Plumo', 'Data');
    expect(Directory(first).existsSync(), isFalse);
    await tester.tap(find.text('Set up a new data folder'));
    await pumpUntil(tester, find.byType(PlumoApp));
    await service.createVault('Garden');
    expect(File(p.join(first, 'vaults', 'registry.json')).existsSync(), isTrue);

    // Change location, as Settings does once the user confirmed.
    final String second = p.join(temp.path, 'Second');
    expect(await host.check(second), isNull);
    // Not awaited: the gate waits for a frame before the move, and a test
    // only produces frames while it pumps.
    unawaited(host.change(second, areas: stores.manager));
    await pumpUntil(tester, find.text("Plumo's data was moved"));
    await tester.tap(find.text('Continue'));
    await pumpUntil(tester, find.byType(PlumoApp));
    expect((await service.listVaults()).single.vault.name, 'Garden');
    expect(Directory(first).existsSync(), isFalse, reason: 'removed');
    expect(
      File(p.join(second, 'vaults', 'registry.json')).existsSync(),
      isTrue,
    );
  }, skip: !Platform.isWindows);
}
