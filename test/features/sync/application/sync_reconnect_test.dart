import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/conflict_state.dart';
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_scope.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Reconnect sync without history (ADR-015, section 4): the remote's tip
/// adopted without touching a note, differing files as no-base conflicts,
/// files on one side only listed to keep or remove, and nothing published
/// until the user has seen the result.
void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncDevice b;

  Future<SyncBinding> bindingOf(SyncDevice d) async =>
      (await d.bindings.load()).bindings.single;

  Future<SyncOutcome> sync(SyncDevice d) async =>
      d.step().run(await bindingOf(d));

  Map<String, List<int>> synced(SyncDevice d) => <String, List<int>>{
    for (final String path in listing(d.folder))
      if (isSyncedPath(path) &&
          File(p.join(d.folder, path)).statSync().type ==
              FileSystemEntityType.file)
        path: File(p.join(d.folder, path)).readAsBytesSync(),
  };

  String read(SyncDevice d, String path) =>
      File(p.join(d.folder, path)).readAsStringSync();

  bool exists(SyncDevice d, String path) =>
      File(p.join(d.folder, path)).existsSync();

  /// B's history, gone: its Git directory deleted, or replaced by one that
  /// shares nothing with the remote.
  Future<void> loseHistory({bool replace = false}) async {
    final SyncBinding bound = await bindingOf(b);
    final Directory dir = Directory(b.bindings.gitDirOf(bound.bindingId));
    dir.deleteSync(recursive: true);
    if (replace) {
      g2.Repository.initBasic(path: dir.path, bare: true).free();
    }
  }

  setUp(() async {
    fixture = SyncFixture(tempFolder('reconnect').path);
    a = fixture.device('a');
    writeText(a.folder, 'Plan.md', 'plan\n');
    writeText(a.folder, 'Shared.md', 'shared\n');
    writeText(a.folder, 'Other.md', 'other\n');
    writeText(a.folder, 'Keep.md', 'keep\n');
    final SyncEnabled up = await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    ) as SyncEnabled;
    b = fixture.device('b');
    await b.enabler.enableWithDownload(
      vault: b.vault,
      storage: b.storage,
      vaultId: up.binding.vaultId,
      remoteUrl: fixture.remote,
    );
  });

  test('a lost history is never a normal sync', () async {
    await loseHistory();

    expect(
      await sync(b),
      isA<SyncNotStarted>().having(
        (SyncNotStarted s) => s.reason,
        'reason',
        SyncStopReason.historyNotIntact,
      ),
    );
  });

  test('differing files keep both versions, one-sided files are kept and '
      'listed, and nothing is sent until the review is done', () async {
    // While B's history is lost, both devices change things.
    writeText(a.folder, 'Plan.md', 'plan, A\n');
    writeText(a.folder, 'From A.md', 'a\n');
    expect(await sync(a), isA<SyncDone>());
    await loseHistory(replace: true);
    writeText(b.folder, 'Plan.md', 'plan, B\n');
    writeText(b.folder, 'From B.md', 'b\n');
    deleteFile(b.folder, 'Other.md');
    final String target = (await bindingOf(b)).target;
    final String? remoteBefore = fixture.remoteTip(target);

    final SyncOutcome outcome = await b.step().reconnect(await bindingOf(b));

    expect(outcome, isA<SyncReconnected>());
    final SyncReconnected r = outcome as SyncReconnected;
    // A deletion here and an addition there look the same: all listed.
    expect(r.review, <String>['From A.md', 'From B.md', 'Other.md']);
    expect(read(b, 'From A.md'), 'a\n');
    expect(read(b, 'From B.md'), 'b\n');
    expect(read(b, 'Other.md'), 'other\n');
    expect(read(b, 'Shared.md'), 'shared\n');
    final ConflictRecord plan = (await readConflictState(b.storage))
        .unresolved
        .single;
    expect(plan.kind, ConflictKind.noBase);
    expect(plan.base, isNull);
    expect(
      <String>{read(b, 'Plan.md'), read(b, plan.copy!.path!)},
      <String>{'plan, A\n', 'plan, B\n'},
    );
    // The old history is kept, under a new name.
    expect(
      Directory(p.dirname(b.bindings.gitDirOf((await bindingOf(b)).bindingId)))
          .listSync()
          .any((FileSystemEntity e) => e.path.contains('.git.corrupt-')),
      isTrue,
    );
    // Nothing is published, and syncing waits for the review.
    expect(fixture.remoteTip(target), remoteBefore);
    expect(
      await sync(b),
      isA<SyncNotStarted>().having(
        (SyncNotStarted s) => s.reason,
        'reason',
        SyncStopReason.reconnectReview,
      ),
    );

    // The user removes the file B had deleted, and keeps the rest.
    await b.step().finishReconnect(
      await bindingOf(b),
      remove: <String>{'Other.md'},
    );
    expect(exists(b, 'Other.md'), isFalse);
    expect(await sync(b), isA<SyncDone>());
    expect(await sync(a), isA<SyncDone>());

    expect(synced(a), synced(b));
    expect(exists(a, 'Other.md'), isFalse);
    expect(read(a, 'From B.md'), 'b\n');
    expect((await readConflictState(a.storage)).unresolved, hasLength(1));
  });

  test('the same files on both sides: nothing to review, and the next sync '
      'joins the histories', () async {
    await loseHistory();

    final SyncReconnected r =
        await b.step().reconnect(await bindingOf(b)) as SyncReconnected;

    expect(r.review, isEmpty);
    expect((await readConflictState(b.storage)).unresolved, isEmpty);
    await b.step().finishReconnect(
      await bindingOf(b),
      remove: const <String>{},
    );
    expect(await sync(b), isA<SyncDone>());
    expect(await sync(a), isA<SyncDone>());
    expect(synced(a), synced(b));
    // And it stays a normal sync from then on.
    writeText(b.folder, 'Keep.md', 'keep, B\n');
    expect(await sync(b), isA<SyncDone>());
    expect(await sync(a), isA<SyncDone>());
    expect(read(a, 'Keep.md'), 'keep, B\n');
  });

  test('only listed files can be removed', () async {
    await loseHistory();
    await b.step().reconnect(await bindingOf(b));

    await expectLater(
      b.step().finishReconnect(await bindingOf(b), remove: <String>{'Keep.md'}),
      throwsArgumentError,
    );
    expect(exists(b, 'Keep.md'), isTrue);
  });

  test('an unreachable remote leaves the history set aside; reconnect can '
      'run again', () async {
    await loseHistory(replace: true);
    final String away = '${fixture.remote}.away';
    Directory(fixture.remote).renameSync(away);

    expect(
      await b.step().reconnect(await bindingOf(b)),
      isA<SyncTransportFailed>(),
    );
    expect(await sync(b), isA<SyncNotStarted>());

    Directory(away).renameSync(fixture.remote);
    expect(
      await b.step().reconnect(await bindingOf(b)),
      isA<SyncReconnected>(),
    );
  });
}
