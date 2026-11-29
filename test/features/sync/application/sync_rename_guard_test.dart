import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Renames and the mass-deletion guard, end to end (F8 of the owner's
/// manual testing, 2026-11-29): a rename loses nothing and passes; edited
/// or duplicated content still stops and asks.
void main() {
  late SyncFixture fixture;

  setUp(() => fixture = SyncFixture(tempFolder('rename_guard').path));

  Future<(SyncDevice, VaultSync)> synced(
    String name, {
    Map<String, String> notes = const <String, String>{
      'Projects/One.md': 'one\n',
      'Projects/Two.md': 'two\n',
      'Projects/Three.md': 'three\n',
      'README.md': 'readme\n',
    },
  }) async {
    final SyncDevice d = fixture.device(name);
    final SyncServices s = SyncServices(
      bindings: d.bindings,
      records: d.records,
      backends: d.backends,
      vaults: d,
    );
    addTearDown(s.stopAll);
    await s.attach(d.vault.id, d.storage, d.hooks);
    notes.forEach(
      (String path, String text) => writeText(d.folder, path, text),
    );
    await s.setUpWithUpload(d.vault, url: fixture.remote);
    return (d, s.of(d.vault.id)!);
  }

  test(
    'renaming a folder that holds most notes syncs without asking',
    () async {
      final (SyncDevice a, VaultSync sync) = await synced('a');
      Directory(p.join(a.folder, 'Projects'))
          .renameSync(p.join(a.folder, 'Work'));
      expect(await sync.sync(), isA<SyncDone>());
    },
  );

  test('the same notes moved and edited still ask', () async {
    final (SyncDevice a, VaultSync sync) = await synced('a');
    Directory(p.join(a.folder, 'Projects'))
        .renameSync(p.join(a.folder, 'Work'));
    for (final String n in <String>['One', 'Two', 'Three']) {
      writeText(a.folder, 'Work/$n.md', 'edited\n');
    }
    expect(await sync.sync(), isA<SyncNeedsConfirmation>());
  });

  test('identical notes deleted, one copy added, still ask', () async {
    final (SyncDevice a, VaultSync sync) = await synced(
      'a',
      notes: const <String, String>{
        'A.md': '',
        'B.md': '',
        'C.md': '',
        'D.md': '',
        'Keep.md': 'keep\n',
      },
    );
    for (final String n in <String>['A', 'B', 'C', 'D']) {
      File(p.join(a.folder, '$n.md')).deleteSync();
    }
    writeText(a.folder, 'Moved.md', '');
    final Object outcome = await sync.sync();
    expect(outcome, isA<SyncNeedsConfirmation>());
    expect((outcome as SyncNeedsConfirmation).deletion.deleted, hasLength(3));
  });

  test('a folder renamed on another device arrives without asking', () async {
    final (SyncDevice a, VaultSync syncA) = await synced('a');
    final SyncDevice b = fixture.device('b');
    final SyncServices sb = SyncServices(
      bindings: b.bindings,
      records: b.records,
      backends: b.backends,
      vaults: b,
    );
    addTearDown(sb.stopAll);
    await sb.attach(b.vault.id, b.storage, b.hooks);
    final String id = File(p.join(a.folder, '.plumo', 'vault.json'))
        .readAsStringSync();
    expect(id, isNotEmpty);
    // B downloads A's vault, then A renames the folder and syncs.
    await sb.setUpWithDownload(
      b.vault,
      vaultId: (await a.bindings.load()).bindings.single.vaultId,
      url: fixture.remote,
    );
    Directory(p.join(a.folder, 'Projects'))
        .renameSync(p.join(a.folder, 'Work'));
    expect(await syncA.sync(), isA<SyncDone>());
    expect(await sb.of(b.vault.id)!.sync(), isA<SyncDone>());
    expect(File(p.join(b.folder, 'Work', 'One.md')).existsSync(), isTrue);
    expect(File(p.join(b.folder, 'Projects', 'One.md')).existsSync(), isFalse);
  });
}
