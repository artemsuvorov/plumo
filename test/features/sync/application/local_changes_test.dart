import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/presentation/sync_status.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Live local changes (F3, owner, 2026-11-29): the status never says "Up
/// to date" over edits no sync has taken. An edit through Plumo shows at
/// once; other editors' changes show at the next exact check (on resume).
void main() {
  late SyncDevice a;
  late VaultSync sync;

  setUp(() async {
    final SyncFixture fixture = SyncFixture(tempFolder('local_changes').path);
    a = fixture.device('a');
    final SyncServices s = SyncServices(
      bindings: a.bindings,
      records: a.records,
      backends: a.backends,
      vaults: a,
    );
    addTearDown(s.stopAll);
    await s.attach(a.vault.id, a.storage, a.hooks);
    writeText(a.folder, 'Plan.md', 'one\n');
    writeText(a.folder, 'Projects/Idea.md', 'idea\n');
    await s.setUpWithUpload(a.vault, url: fixture.remote);
    sync = s.of(a.vault.id)!;
    await sync.checkLocalChanges(); // Startup recovery has run.
  });

  bool local() => (sync.activity as SyncIdle).localChanges;

  test('after a sync, nothing is pending', () {
    expect(local(), isFalse);
    expect(syncStatusText(sync.activity).headline, isNot(notSyncedYet));
  });

  test('an edit through Plumo shows at once, and a sync clears it', () async {
    await a.storage.writeText(VaultPath.parse('Plan.md'), 'two\n');
    expect(local(), isTrue);
    expect(syncStatusText(sync.activity).headline, notSyncedYet);
    expect(await sync.sync(), isA<SyncDone>());
    expect(local(), isFalse);
  });

  test('a file sync does not take is no pending change', () async {
    await a.storage.writeBytes(VaultPath.parse('photo.png'), <int>[1, 2]);
    await a.storage.writeText(VaultPath.parse('notes.txt'), 'x');
    await sync.checkLocalChanges();
    expect(local(), isFalse);
  });

  test('a folder of notes deleted is found by the exact check', () async {
    await a.storage.delete(VaultPath.parse('Projects'), recursive: true);
    await sync.checkLocalChanges();
    expect(local(), isTrue);
  });

  test('another editor\'s change shows at the next check, and so does its '
      'undoing', () async {
    File(p.join(a.folder, 'Plan.md')).writeAsStringSync('elsewhere\n');
    expect(local(), isFalse, reason: 'not seen until checked');
    await sync.checkLocalChanges();
    expect(local(), isTrue);
    File(p.join(a.folder, 'Plan.md')).writeAsStringSync('one\n');
    await sync.checkLocalChanges();
    expect(local(), isFalse);
  });
}
