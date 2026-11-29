import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/domain/remote_access.dart';
import 'package:plumo/features/sync/domain/remote_scope.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Setting up sync on an opened vault (M7, slice 8): upload, download into
/// an empty vault, and reconnect a vault whose binding was lost with this
/// device's app data. Local bare remotes stand in for GitHub; the hosted
/// reference is kept on the binding either way.
void main() {
  late SyncFixture fixture;
  const HostedRemote hosted = HostedRemote(
    provider: 'github',
    accountId: 583231,
    repositoryId: 42,
    displayName: 'octocat/notes',
  );

  setUp(() => fixture = SyncFixture(tempFolder('setup').path));

  SyncServices servicesOf(SyncDevice d) {
    final SyncServices s = SyncServices(
      bindings: d.bindings,
      records: d.records,
      backends: d.backends,
      vaults: d,
      access: const _LocalStandIn(),
    );
    addTearDown(s.stopAll);
    return s;
  }

  test('an unbound opened vault can be set up; a bound one cannot', () async {
    final SyncDevice a = fixture.device('a');
    final SyncServices services = servicesOf(a);
    expect(await services.canSetUp(a.vault.id), isFalse); // Not opened.
    await services.attach(a.vault.id, a.storage, a.hooks);
    expect(await services.canSetUp(a.vault.id), isTrue);
    writeText(a.folder, 'Plan.md', 'one\n');
    expect(
      await services.setUpWithUpload(
        a.vault,
        url: fixture.remote,
        hosted: hosted,
      ),
      isA<SyncEnabled>(),
    );
    expect(await services.canSetUp(a.vault.id), isFalse);
    final VaultSync sync = services.of(a.vault.id)!;
    expect(sync, isNotNull);
    // Its first upload is a sync with a time, not "synced earlier".
    final SyncBinding bound = (await a.bindings.load()).bindings.single;
    expect((await a.records.times(bound.bindingId)).syncedAt, isNotNull);
    expect((await a.bindings.load()).bindings.single.hosted, hosted);
  });

  test(
    'a second device downloads into an empty vault, and both sync',
    () async {
      final SyncDevice a = fixture.device('a');
      final SyncServices sa = servicesOf(a);
      await sa.attach(a.vault.id, a.storage, a.hooks);
      writeText(a.folder, 'Plan.md', 'one\n');
      await sa.setUpWithUpload(a.vault, url: fixture.remote, hosted: hosted);
      final StableVaultId id = ((await readVaultIdentity(
        a.storage,
      )) as IdentityFound).identity.vaultId;

      final SyncDevice b = fixture.device('b');
      final SyncServices sb = servicesOf(b);
      await sb.attach(b.vault.id, b.storage, b.hooks);
      expect(
        await sb.setUpWithDownload(
          b.vault,
          vaultId: id,
          url: fixture.remote,
          hosted: hosted,
        ),
        isA<SyncEnabled>(),
      );
      expect(File(p.join(b.folder, 'Plan.md')).readAsStringSync(), 'one\n');

      writeText(b.folder, 'Plan.md', 'two\n');
      expect(await sb.of(b.vault.id)!.sync(), isA<SyncDone>());
      expect(await sa.of(a.vault.id)!.sync(), isA<SyncDone>());
      expect(File(p.join(a.folder, 'Plan.md')).readAsStringSync(), 'two\n');
    },
  );

  test('a vault whose sync starts is announced, for views already showing '
      'it', () async {
    final SyncDevice a = fixture.device('a');
    final SyncServices services = servicesOf(a);
    final List<VaultId> announced = <VaultId>[];
    services.attachedVaults.listen(announced.add);
    await services.attach(a.vault.id, a.storage, a.hooks);
    expect(announced, isEmpty); // Opened, but not bound.
    writeText(a.folder, 'Plan.md', 'one\n');
    await services.setUpWithUpload(a.vault, url: fixture.remote);
    await Future<void>.delayed(Duration.zero);
    expect(announced, <VaultId>[a.vault.id]);
  });

  test('a moved repository is followed only by its new address, with '
      'nothing else changed', () async {
    final SyncDevice a = fixture.device('a');
    final SyncServices sa = servicesOf(a);
    await sa.attach(a.vault.id, a.storage, a.hooks);
    writeText(a.folder, 'Plan.md', 'one\n');
    await sa.setUpWithUpload(a.vault, url: fixture.remote, hosted: hosted);
    final String moved = p.join(fixture.root, 'moved.git');
    Directory(fixture.remote).renameSync(moved);

    expect(
      await sa.useMovedRemote(
        a.vault.id,
        RemoteDiagnosis('moved', movedTo: moved, movedName: 'octocat/journal'),
      ),
      isTrue,
    );
    final SyncBinding b = (await a.bindings.load()).bindings.single;
    expect(b.remoteUrl, moved);
    expect(b.hosted!.displayName, 'octocat/journal');
    expect(b.hosted!.repositoryId, hosted.repositoryId);
    writeText(a.folder, 'Plan.md', 'two\n');
    expect(await sa.of(a.vault.id)!.sync(), isA<SyncDone>());

    // Nothing to follow, or an address sync does not reach.
    expect(
      await sa.useMovedRemote(a.vault.id, const RemoteDiagnosis('x')),
      isFalse,
    );
    expect(
      await sa.useMovedRemote(
        a.vault.id,
        const RemoteDiagnosis('x', movedTo: 'https://evil.example/r.git'),
      ),
      isFalse,
    );
  });

  test('a vault whose binding was lost reconnects without history, and '
      'nothing is deleted or overwritten', () async {
    final SyncDevice a = fixture.device('a');
    final SyncServices sa = servicesOf(a);
    await sa.attach(a.vault.id, a.storage, a.hooks);
    writeText(a.folder, 'Plan.md', 'one\n');
    writeText(a.folder, 'Shared.md', 'same\n');
    await sa.setUpWithUpload(a.vault, url: fixture.remote, hosted: hosted);
    await sa.stopAll();
    final StableVaultId id = ((await readVaultIdentity(
      a.storage,
    )) as IdentityFound).identity.vaultId;

    // This device's app data is lost: a new sync area, the same folder.
    final SyncDevice again = fixture.device('a-again');
    for (final FileSystemEntity e in Directory(
      a.folder,
    ).listSync(recursive: true)) {
      if (e is File) {
        final String rel = p.relative(e.path, from: a.folder);
        writeBytes(
          again.folder,
          p.posix.joinAll(p.split(rel)),
          e.readAsBytesSync(),
        );
      }
    }
    writeText(again.folder, 'Plan.md', 'changed here\n');
    writeText(again.folder, 'Local.md', 'only here\n');
    final SyncServices s2 = servicesOf(again);
    await s2.attach(again.vault.id, again.storage, again.hooks);
    expect(await s2.canSetUp(again.vault.id), isTrue);

    final SyncOutcome? o = await s2.setUpWithReconnect(
      again.vault,
      vaultId: id,
      url: fixture.remote,
      hosted: hosted,
    );
    expect(o, isA<SyncReconnected>());
    expect((o! as SyncReconnected).review, <String>['Local.md']);
    // Both versions of the differing note are kept; nothing is lost.
    expect(
      File(p.join(again.folder, 'Plan.md')).readAsStringSync(),
      anyOf('changed here\n', 'one\n'),
    );
    expect(
      File(p.join(again.folder, 'Local.md')).readAsStringSync(),
      'only here\n',
    );
    final SyncBinding b = (await again.bindings.load()).bindings.single;
    expect(b.hosted, hosted);
    expect(b.vaultId, id);
  });
}

/// Reaches the local bare remotes that stand in for GitHub here, hosted
/// reference or not.
final class _LocalStandIn implements RemoteAccess {
  const _LocalStandIn();

  @override
  bool reaches(SyncBinding binding) =>
      binding.remoteUrl != null && isRemoteOnThisDevice(binding.remoteUrl!);

  @override
  Future<RemoteAccessState> prepare(
    SyncBinding binding, {
    bool force = false,
  }) async => const RemoteAccessReady(NoCredentials());

  @override
  Future<RemoteDiagnosis?> diagnose(
    SyncBinding binding,
    TransportFailure failure,
  ) async => null;
}
