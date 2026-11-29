import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_record.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Check now (owner, 2026-11-29): scans this device's files and fetches
/// the remote's state, and never pushes, merges, or changes a note. What it
/// finds, and when, is what the status says.
void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncDevice b;
  late VaultSync syncA;
  late VaultSync syncB;
  DateTime clock = DateTime.utc(2026, 11, 29, 10);

  SyncServices servicesOf(SyncDevice d) {
    final SyncServices s = SyncServices(
      bindings: d.bindings,
      records: d.records,
      backends: d.backends,
      vaults: d,
    );
    addTearDown(s.stopAll);
    return s;
  }

  setUp(() async {
    fixture = SyncFixture(tempFolder('check').path);
    a = fixture.device('a');
    final SyncServices sa = servicesOf(a);
    await sa.attach(a.vault.id, a.storage, a.hooks);
    writeText(a.folder, 'Plan.md', 'one\n');
    await sa.setUpWithUpload(a.vault, url: fixture.remote);
    final StableVaultId id = ((await readVaultIdentity(
      a.storage,
    )) as IdentityFound).identity.vaultId;
    b = fixture.device('b');
    final SyncServices sb = servicesOf(b);
    await sb.attach(b.vault.id, b.storage, b.hooks);
    await sb.setUpWithDownload(b.vault, vaultId: id, url: fixture.remote);
    // VaultSyncs with a clock, as the app's would be with the real one.
    syncA = VaultSync(
      vault: a.vault.id,
      bindings: a.bindings,
      records: a.records,
      storage: a.storage,
      hooks: a.hooks,
      step: a.step,
      now: () => clock,
    );
    syncB = VaultSync(
      vault: b.vault.id,
      bindings: b.bindings,
      records: b.records,
      storage: b.storage,
      hooks: b.hooks,
      step: b.step,
      now: () => clock,
    );
    addTearDown(syncA.close);
    addTearDown(syncB.close);
  });

  test(
    'a vault synced before times were kept is never "not synced yet"',
    () async {
      // As a version that kept no times left it.
      await a.records.saveTimes(
        (await a.bindings.load()).bindings.single.bindingId,
        SyncTimes.none,
      );
      expect(await syncA.recover(), isA<NothingToRecover>());
      final SyncIdle idle = syncA.activity as SyncIdle;
      expect(idle.times.syncedAt, isNull);
      expect(idle.syncedBefore, isTrue);
    },
  );

  test('in step: in sync, and when it was checked is kept', () async {
    final SyncOutcome o = await syncA.check();
    expect(o, isA<SyncChecked>());
    expect((o as SyncChecked).inSync, isTrue);
    final SyncBinding binding = (await a.bindings.load()).bindings.single;
    final SyncTimes times = await a.records.times(binding.bindingId);
    expect(times.checkedAt, clock);
    expect(times.syncedAt, isNot(clock), reason: 'a check is not a sync');
  });

  test(
    'changes on the other device are found, and nothing here changes',
    () async {
      writeText(b.folder, 'Plan.md', 'from b\n');
      expect(await syncB.sync(), isA<SyncDone>());

      final SyncBinding before = (await a.bindings.load()).bindings.single;
      final List<String> files = listing(a.folder);
      final SyncOutcome o = await syncA.check();
      expect((o as SyncChecked).incoming, isTrue);
      expect(o.localChanges, isFalse);
      expect(File(p.join(a.folder, 'Plan.md')).readAsStringSync(), 'one\n');
      expect(listing(a.folder), files);
      expect((await a.bindings.load()).bindings.single, before);
      expect(
        (await a.step().run(before)) is SyncDone,
        isTrue,
        reason: 'a sync then brings them',
      );
      expect(File(p.join(a.folder, 'Plan.md')).readAsStringSync(), 'from b\n');
    },
  );

  test('local edits are found and not sent', () async {
    final String tip = fixture.remoteTip(
      (await a.bindings.load()).bindings.single.target,
    )!;
    writeText(a.folder, 'Plan.md', 'edited\n');
    final SyncOutcome o = await syncA.check();
    expect((o as SyncChecked).localChanges, isTrue);
    expect(o.incoming, isFalse);
    expect(
      fixture.remoteTip((await a.bindings.load()).bindings.single.target),
      tip,
      reason: 'nothing pushed',
    );
    expect((syncA.activity as SyncIdle).localChanges, isTrue);
  });

  test('a sync that ends in step records when it synced', () async {
    clock = DateTime.utc(2026, 11, 29, 11);
    writeText(a.folder, 'Plan.md', 'two\n');
    expect(await syncA.sync(), isA<SyncDone>());
    final SyncTimes t = (syncA.activity as SyncIdle).times;
    expect(t.syncedAt, clock);
    expect(t.checkedAt, clock);
  });
}
