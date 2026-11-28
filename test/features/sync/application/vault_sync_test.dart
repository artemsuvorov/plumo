import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// The sync of one vault as the app runs it: one step at a time, its
/// activity, cancellation, and "committed locally, not yet synced".
void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late VaultSync sync;

  setUp(() async {
    fixture = SyncFixture(tempFolder('vault-sync').path);
    a = fixture.device('a');
    writeText(a.folder, 'Plan.md', 'plan\n');
    writeText(a.folder, 'Other.md', 'other\n');
    await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    );
    sync = VaultSync(
      vault: a.vault.id,
      bindings: a.bindings,
      records: a.records,
      step: a.step,
      storage: a.storage,
      hooks: a.hooks,
    );
  });

  tearDown(() async {
    try {
      await sync.close();
    } on StateError {
      // Closed by the test.
    }
  });

  test('a sync runs, then is idle with its outcome', () async {
    final List<SyncActivity> seen = <SyncActivity>[];
    sync.changes.listen(seen.add);
    writeText(a.folder, 'Plan.md', 'changed\n');

    final SyncOutcome outcome = await sync.sync();

    expect(outcome, isA<SyncDone>());
    expect(seen.first, isA<SyncRunning>());
    final SyncIdle idle = sync.activity as SyncIdle;
    expect(idle.last, same(outcome));
    expect(idle.unpublished, isFalse);
  });

  test('a second request joins the running sync', () async {
    final Future<SyncOutcome> first = sync.sync();
    final Future<SyncOutcome> second = sync.sync();

    expect(await second, same(await first));
  });

  test('Cancel before the fetch stops the step; nothing is sent', () async {
    writeText(a.folder, 'Plan.md', 'changed\n');
    final String target = (await a.bindings.load()).bindings.single.target;
    final String? before = fixture.remoteTip(target);
    late bool cancelled;
    a.hooks.onSave = () {
      expect((sync.activity as SyncRunning).canCancel, isTrue);
      cancelled = sync.cancel();
    };

    final SyncOutcome outcome = await sync.sync();

    expect(cancelled, isTrue);
    expect(outcome, isA<SyncCancelled>());
    expect(fixture.remoteTip(target), before);
    expect((sync.activity as SyncIdle).unpublished, isTrue);
  });

  test('once the push starts, Cancel is unavailable and the push runs to '
      'its end', () async {
    writeText(a.folder, 'Plan.md', 'changed\n');
    final List<bool> refused = <bool>[];
    final List<SyncRunning> running = <SyncRunning>[];
    sync.changes.listen((SyncActivity s) {
      if (s is SyncRunning && s.pushStarted) {
        running.add(s);
        // While the push runs: the step is still running, and refuses.
        expect(sync.activity, isA<SyncRunning>());
        refused.add(!sync.cancel());
      }
    });

    final SyncDone done = await sync.sync() as SyncDone;

    expect(done.push, isA<PushSucceeded>());
    expect(running.single.canCancel, isFalse);
    expect(refused.single, isTrue);
  });

  test('a cancellation token refuses once the push started, and says so', () {
    final TransferCancellation c = TransferCancellation();
    int started = 0;
    c.onPushStart(() => started++);

    expect(c.startPush(), isTrue);
    expect(started, 1);
    expect(c.cancel(), isFalse);
    expect(c.requested, isFalse);
  });

  test('an unreachable remote: committed locally, not yet synced, until a '
      'later sync sends it', () async {
    final String away = '${fixture.remote}.away';
    Directory(fixture.remote).renameSync(away);
    writeText(a.folder, 'Plan.md', 'changed offline\n');

    final SyncOutcome failed = await sync.sync();

    expect(failed, isA<SyncTransportFailed>());
    expect((sync.activity as SyncIdle).unpublished, isTrue);

    Directory(away).renameSync(fixture.remote);
    expect(await sync.sync(), isA<SyncDone>());
    expect((sync.activity as SyncIdle).unpublished, isFalse);
  });

  test('once closed, nothing more runs, so a data-root move is safe', () async {
    writeText(a.folder, 'Plan.md', 'changed\n');
    final String target = (await a.bindings.load()).bindings.single.target;
    final String? before = fixture.remoteTip(target);
    await sync.close();

    await expectLater(sync.sync(), throwsA(isA<SyncStopped>()));
    await expectLater(sync.recover(), throwsA(isA<SyncStopped>()));
    expect(fixture.remoteTip(target), before);
  });

  test('recovery with no record does nothing', () async {
    expect(await sync.recover(), isA<NothingToRecover>());
  });
}
