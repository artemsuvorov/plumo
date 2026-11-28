// The in-process restart of a change of data location, compared with
// ADR-016's restart protocol (section 4): a new process that takes the
// locks again and opens the moved root read-only for verification.
//
// What the protocol needs from a restart, and how the in-process one is
// shown to give it, with the real stores and an open SQLite index:
// - nothing of the old run writes the source after the copy: every store
//   refuses writes once prepared, and the source is byte-identical when
//   verification starts;
// - no handle to the source stays open: on Windows a file that is open
//   cannot be deleted, and completing the move deletes the whole source;
// - no other process can take either root, or start, in between: the
//   instance lock stays held throughout, and both root locks are taken
//   again before verification;
// - verification is read-only: the stores over the new root are built
//   closed.
// The same checks run with a real process boundary instead, and both end
// in the same state.
@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/app/app_stores.dart';
import 'package:plumo/core/write_gate.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/data/data_root_files.dart';
import 'package:plumo/features/data_root/data/root_manifest_reader.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';
import 'package:plumo/features/data_root/domain/known_folders.dart';
import 'package:plumo/features/data_root/domain/root_manifest.dart';
import 'package:plumo/features/data_root/domain/volume_facts.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/workspace/domain/workspace_snapshot.dart';

import '../support/lock_child_process.dart';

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

const VaultId _vault = VaultId('0123456789abcdef0123456789abcdef');

void main() {
  late Directory temp;
  late _Folders folders;
  late WindowsDataRootLocations at;
  late String first;
  late String second;
  late String vault;
  final List<DataRootStartup> started = <DataRootStartup>[];

  setUpAll(LockChild.compile);

  setUp(() async {
    temp = Directory(
      Directory.systemTemp
          .createTempSync('plumo_equiv_')
          .resolveSymbolicLinksSync(),
    );
    final String local = p.join(temp.path, 'Local');
    Directory(local).createSync();
    Directory(p.join(temp.path, 'Roaming')).createSync();
    Directory(p.join(temp.path, 'Program')).createSync();
    folders = _Folders(local, p.join(temp.path, 'Roaming'));
    at = WindowsDataRootLocations(
      localAppData: local,
      roamingAppData: folders.roaming,
    );
    first = p.join(temp.path, 'First');
    second = p.join(temp.path, 'Second');
    vault = p.join(temp.path, 'Vault');
    Directory(vault).createSync();
    for (int i = 0; i < 20; i++) {
      File(p.join(vault, 'note $i.md'))
          .writeAsStringSync('# Note $i\n\n[[note ${i + 1}]] #tag$i\n');
    }
    final RootId id = RootId('11111111111111111111111111111111');
    Directory(first).createSync();
    await writeRecord(
      File(p.join(first, DataRootFileNames.marker)),
      DataRootMarker(rootId: id, createdAt: DateTime.utc(2026)).toJson(),
    );
    Directory(at.bootstrapFolder).createSync(recursive: true);
    await writeRecord(
      File(at.bootstrapFile),
      Bootstrap(mode: RootMode.custom, customPath: first, rootId: id).toJson(),
    );
  });

  tearDown(() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    temp.deleteSync(recursive: true);
  });

  DataRootStartup startup() {
    final DataRootStartup s = DataRootStartup.windows(
      knownFolders: folders,
      volumes: _Volumes(),
      programFolder: p.join(temp.path, 'Program'),
    );
    started.add(s);
    return s;
  }

  /// The app's stores over [root] in use, with data and an open index.
  Future<AppStores> running(String root) async {
    final AppStores stores = AppStores.over(root, AreaLayout.dataRoot);
    await stores.registry.save(<Vault>[
      Vault(id: _vault, name: 'Garden', location: ExternalVaultLocation(vault)),
    ]);
    await stores.settings.save(AppSettings.defaults);
    await stores.layouts.save(_vault, WorkspaceSnapshot.empty);
    await stores.indexes.open(
      _vault,
      vault,
      SerializedVaultStorage(LocalVaultStorage(vault)),
    );
    await stores.indexes.idleAll();
    return stores;
  }

  /// What another account's Plumo can take now.
  Future<List<String>> outsider() async {
    final String otherLock = p.join(temp.path, 'Other', 'Plumo', 'i.lock');
    Directory(p.dirname(p.dirname(otherLock))).createSync(recursive: true);
    final List<String> outcomes = <String>[];
    for (final String root in <String>[first, second]) {
      final LockChild other = await LockChild.start(<Map<String, Object?>>[
        instanceStep(otherLock),
        rootStep(root, kind: 'created'),
      ]);
      outcomes.add(other.outcomes.last);
      await other.release();
    }
    final LockChild same = await LockChild.start(<Map<String, Object?>>[
      instanceStep(at.instanceLockFile),
    ]);
    outcomes.add(same.outcomes.last);
    await same.release();
    return outcomes;
  }

  /// Verifies and completes, and returns what is on disk afterwards.
  Future<({Bootstrap bootstrap, RootManifest moved})> verifyAndComplete(
    DataRootStartup s,
    StartupVerifying verifying,
    RootManifest source,
  ) async {
    // The protocol's guarantees while verification runs.
    expect(await outsider(), <String>['busy', 'busy', 'busy']);
    expect(
      source.differencesFrom(await readRootManifest(first)),
      isEmpty,
      reason: 'nothing wrote the source after the copy',
    );
    final AppStores checking = await AppStores.readOnly(
      verifying.root,
      verifying.layout,
    );
    await expectLater(
      checking.settings.save(AppSettings.defaults),
      throwsA(isA<StoreClosedForMove>()),
    );
    expect((await checking.manager.validate(second)).allowsSwitch, isTrue);

    final StartupState done = await s.finishVerification(passed: true);
    expect(
      done,
      isA<StartupReady>()
          .having((StartupReady r) => r.root, 'root', second)
          .having((StartupReady r) => r.notice, 'notice', MoveNotice.moved),
    );
    // Deleted entirely: on Windows, proof that no handle to any of its
    // files, the index database included, was still open.
    expect(Directory(first).existsSync(), isFalse);
    final Bootstrap after = (await readRecord(
      File(at.bootstrapFile),
      Bootstrap.fromJson,
    ) as RecordFound<Bootstrap>).record;
    return (bootstrap: after, moved: await readRootManifest(second));
  }

  test('the in-process restart gives what a new process gives', () async {
    // In process: the app's own stores are closed by the move, and the
    // startup protocol runs again in the same process.
    final DataRootStartup s = startup();
    expect(await s.run(), isA<StartupReady>());
    final AppStores stores = await running(first);
    final StartupState verifying = await s.changeLocation(
      second,
      areas: stores.manager,
      vaultFolders: <String>[vault],
    );
    expect(verifying, isA<StartupVerifying>());
    // Every old store refuses writes, and no background work restarts.
    final Matcher closed = throwsA(isA<StoreClosedForMove>());
    await expectLater(stores.settings.save(AppSettings.defaults), closed);
    await expectLater(stores.registry.save(<Vault>[]), closed);
    await expectLater(
      stores.layouts.save(_vault, WorkspaceSnapshot.empty),
      closed,
    );
    await expectLater(
      stores.indexes.open(
        _vault,
        vault,
        SerializedVaultStorage(LocalVaultStorage(vault)),
      ),
      closed,
    );
    await stores.indexes.reconcileAll();
    final RootManifest source = await readRootManifest(first);
    final ({Bootstrap bootstrap, RootManifest moved}) inProcess =
        await verifyAndComplete(s, verifying as StartupVerifying, source);
    expect(inProcess.bootstrap.move, isNull);
    expect(inProcess.bootstrap.customPath, second);
    expect(
      source.differencesFrom(inProcess.moved),
      isEmpty,
      reason: 'the new root holds exactly what the source held',
    );
  });

  // The same move with a process boundary instead: the first process ends
  // after the switch, as ADR-016 describes, and a new one verifies.
  test('a relaunch after the switch ends in the same state', () async {
    final DataRootStartup s = startup();
    await s.run();
    final AppStores stores = await running(first);
    await s.changeLocation(
      second,
      areas: stores.manager,
      vaultFolders: <String>[vault],
    );
    final RootManifest source = await readRootManifest(first);
    // The process ends: its locks go.
    await s.release();
    final DataRootStartup next = startup();
    final StartupState verifying = await next.run();
    expect(verifying, isA<StartupVerifying>());
    final ({Bootstrap bootstrap, RootManifest moved}) relaunched =
        await verifyAndComplete(next, verifying as StartupVerifying, source);
    expect(relaunched.bootstrap.move, isNull);
    expect(relaunched.bootstrap.customPath, second);
    expect(source.differencesFrom(relaunched.moved), isEmpty);
  });
}
