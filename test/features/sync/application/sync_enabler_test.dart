import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/domain/sync_backend.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_repository.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';

import '../support/git_fixtures.dart';
import '../support/push_outcome_backends.dart';
import '../support/sync_fixture.dart';

void main() {
  late SyncFixture fixture;

  setUp(() => fixture = SyncFixture(tempFolder('enable').path));

  /// Notes in every shape the first upload must take or leave.
  void writeVault(String folder) {
    writeText(folder, 'Plan.md', '# Plan\r\n');
    writeText(folder, 'Ideas/Заметка.md', 'Текст\n');
    writeBytes(folder, 'Bom.md', <int>[0xEF, 0xBB, 0xBF, ...utf8.encode('x')]);
    writeBytes(folder, 'image.png', <int>[1, 2, 3]);
    writeText(folder, '.obsidian/workspace.md', 'hidden\n');
    writeText(folder, 'Notes.txt', 'not Markdown\n');
  }

  Future<SyncEnabled> upload(SyncDevice d) async {
    final EnableOutcome outcome = await d.enabler.enableWithUpload(
      vault: d.vault,
      storage: d.storage,
      remoteUrl: fixture.remote,
    );
    expect(outcome, isA<SyncEnabled>());
    return outcome as SyncEnabled;
  }

  Future<List<WorkingChange>> changesOf(SyncDevice d, SyncBinding b) async {
    final SyncBackend backend = await d.backends.open(b);
    try {
      return await backend.changes();
    } finally {
      await backend.close();
    }
  }

  group('the first upload', () {
    test(
      'records the notes and .plumo/, pushes, and saves the binding',
      () async {
        final SyncDevice a = fixture.device('a');
        writeVault(a.folder);
        final List<String> before = listing(a.folder);

        final SyncEnabled enabled = await upload(a);

        expect(enabled.push, isA<PushSucceeded>());
        expect(enabled.files, 4, reason: '3 notes and .plumo/vault.json');
        final SyncBinding b = enabled.binding;
        expect(b.firstRevision, isNotNull);
        expect(b.lastPushed, b.firstRevision);
        expect(fixture.remoteTip(b.target), b.firstRevision);
        expect((await a.bindings.load()).bindings, <SyncBinding>[b]);
        // Only .plumo/ was added to the vault.
        expect(
          listing(a.folder),
          <String>[...before, '.plumo', '.plumo/vault.json']..sort(),
        );
        final IdentityRead identity = await readVaultIdentity(a.storage);
        expect((identity as IdentityFound).identity.vaultId, b.vaultId);
        // What is not synced stays as it is, and shows as a change.
        expect(
          (await changesOf(a, b)).map((WorkingChange c) => c.path),
          unorderedEquals(<String>[
            '.obsidian/workspace.md',
            'Notes.txt',
            'image.png',
          ]),
        );
      },
    );

    test('keeps an identity the vault already has', () async {
      final SyncDevice a = fixture.device('a');
      writeText(a.folder, 'a.md', 'a\n');
      final StableVaultId id = StableVaultId.generate();
      await writeVaultIdentity(a.storage, VaultIdentity(id));

      expect((await upload(a)).binding.vaultId, id);
    });

    test('reports folders that hold their own repository', () async {
      final SyncDevice a = fixture.device('a');
      writeText(a.folder, 'a.md', 'a\n');
      writeText(a.folder, 'Projects/tool/.git/HEAD', 'ref: refs/heads/main\n');
      writeText(a.folder, 'Projects/tool/readme.md', 'x\n');

      final SyncEnabled enabled = await upload(a);

      expect(enabled.nestedRepositories, <String>['Projects/tool']);
      expect(enabled.files, 2, reason: 'a.md and .plumo/vault.json');
    });

    test('a vault holding .git is refused, and nothing is written', () async {
      final SyncDevice a = fixture.device('a');
      writeText(a.folder, 'a.md', 'a\n');
      writeText(a.folder, '.git/HEAD', 'ref: refs/heads/main\n');
      final List<String> before = listing(a.folder);

      final EnableOutcome outcome = await a.enabler.enableWithUpload(
        vault: a.vault,
        storage: a.storage,
        remoteUrl: fixture.remote,
      );

      expect(
        (outcome as EnableRefused).reason,
        EnableRefusal.gitRepositoryInVault,
      );
      expect(listing(a.folder), before);
      expect((await a.bindings.load()).bindings, isEmpty);
      expect(a.bindings.folder.existsSync(), isFalse);
    });

    test('a remote that already holds the vault refuses a second first '
        'upload, and the new history is removed', () async {
      final SyncDevice a = fixture.device('a');
      writeText(a.folder, 'a.md', 'a\n');
      final SyncEnabled first = await upload(a);
      // Another device with the same identity, as a copied folder has.
      final SyncDevice b = fixture.device('b');
      writeText(b.folder, 'a.md', 'a\n');
      await writeVaultIdentity(b.storage, VaultIdentity(first.binding.vaultId));
      final List<String> before = listing(b.folder);

      final EnableOutcome outcome = await b.enabler.enableWithUpload(
        vault: b.vault,
        storage: b.storage,
        remoteUrl: fixture.remote,
      );

      expect((outcome as EnableRefused).reason, EnableRefusal.remoteHasHistory);
      expect(listing(b.folder), before);
      expect((await b.bindings.load()).bindings, isEmpty);
      expect(
        b.bindings.folder.listSync(),
        isEmpty,
        reason: 'the Git directory made for it is gone',
      );
      expect(fixture.remoteTip(first.binding.target), first.binding.lastPushed);
    });

    test('an unreadable identity is refused, never replaced', () async {
      final SyncDevice a = fixture.device('a');
      writeText(a.folder, '.plumo/vault.json', '{"format":');

      final EnableOutcome outcome = await a.enabler.enableWithUpload(
        vault: a.vault,
        storage: a.storage,
        remoteUrl: fixture.remote,
      );

      expect(
        (outcome as EnableRefused).reason,
        EnableRefusal.identityUnreadable,
      );
      expect(
        File(p.join(a.folder, '.plumo', 'vault.json')).readAsStringSync(),
        '{"format":',
      );
    });
  });

  // F2 (owner, 2026-11-29): published only once the remote is confirmed
  // to hold the first revision; an uncertain push is settled by a fetch.
  group('the first push', () {
    const TransportFailure dropped = TransportFailure(
      TransportFailureKind.connection,
      'dropped',
    );

    Future<SyncEnabled> uploadWith(
      SyncDevice d,
      PushOutcome outcome, {
      bool land = false,
    }) async {
      writeText(d.folder, 'Plan.md', 'one\n');
      final SyncEnabler enabler = SyncEnabler(
        bindings: d.bindings,
        backends: PushOutcomeBackends(d.backends, outcome, land: land),
      );
      return await enabler.enableWithUpload(
        vault: d.vault,
        storage: d.storage,
        remoteUrl: fixture.remote,
      ) as SyncEnabled;
    }

    test('uncertain but landed: settled by a fetch, published', () async {
      final SyncEnabled e = await uploadWith(
        fixture.device('a'),
        const PushUncertain(dropped),
        land: true,
      );
      expect(e.published, isTrue);
      expect(e.binding.lastPushed, e.binding.firstRevision);
      expect(e.binding.uncertainPush, isNull);
    });

    test('uncertain and not landed: not published, still uncertain', () async {
      final SyncEnabled e = await uploadWith(
        fixture.device('a'),
        const PushUncertain(dropped),
      );
      expect(e.published, isFalse);
      expect(e.binding.lastPushed, isNull);
      expect(e.binding.uncertainPush, isNotNull);
    });

    test('refused or not started: not published, binding kept', () async {
      for (final PushOutcome o in <PushOutcome>[
        const PushRefused('no'),
        const PushNotStarted(failure: dropped),
      ]) {
        final SyncDevice d = fixture.device('d${o.hashCode}');
        final SyncEnabled e = await uploadWith(d, o);
        expect(e.published, isFalse);
        expect(e.binding.lastPushed, isNull);
        expect((await d.bindings.load()).bindings, hasLength(1));
      }
    });
  });

  group('the first download', () {
    late SyncDevice a;
    late SyncEnabled uploaded;

    setUp(() async {
      a = fixture.device('a');
      writeVault(a.folder);
      uploaded = await upload(a);
    });

    Future<EnableOutcome> download(SyncDevice d, {StableVaultId? id}) =>
        d.enabler.enableWithDownload(
          vault: d.vault,
          storage: d.storage,
          vaultId: id ?? uploaded.binding.vaultId,
          remoteUrl: fixture.remote,
        );

    Map<String, List<int>> synced(String folder) => <String, List<int>>{
      for (final String path in listing(folder))
        if (File(p.join(folder, path)).statSync().type ==
                FileSystemEntityType.file &&
            (path.startsWith('.plumo/') ||
                (path.endsWith('.md') && !path.startsWith('.obsidian'))))
          path: File(p.join(folder, path)).readAsBytesSync(),
    };

    test(
      'writes every synced file byte for byte into an empty folder',
      () async {
        final SyncDevice b = fixture.device('b');

        final EnableOutcome outcome = await download(b);

        final SyncEnabled enabled = outcome as SyncEnabled;
        expect(enabled.files, 4);
        expect(synced(b.folder), synced(a.folder));
        expect(enabled.binding.firstRevision, uploaded.binding.firstRevision);
        expect(enabled.binding.lastPushed, uploaded.binding.firstRevision);
        expect(await changesOf(b, enabled.binding), isEmpty);
      },
    );

    test('completes a download that was interrupted', () async {
      final SyncDevice b = fixture.device('b');
      writeBytes(
        b.folder,
        'Plan.md',
        File(p.join(a.folder, 'Plan.md')).readAsBytesSync(),
      );

      expect(await download(b), isA<SyncEnabled>());
      expect(synced(b.folder), synced(a.folder));
    });

    test('a folder with other files is refused and left alone', () async {
      final SyncDevice b = fixture.device('b');
      writeText(b.folder, 'Plan.md', 'my own plan\n');
      final List<String> before = listing(b.folder);

      final EnableOutcome outcome = await download(b);

      expect((outcome as EnableRefused).reason, EnableRefusal.folderNotEmpty);
      expect(listing(b.folder), before);
      expect(
        File(p.join(b.folder, 'Plan.md')).readAsStringSync(),
        'my own plan\n',
      );
      expect((await b.bindings.load()).bindings, isEmpty);
    });

    test('a remote without the vault is refused', () async {
      final SyncDevice b = fixture.device('b');

      final EnableOutcome none = await download(
        b,
        id: StableVaultId.generate(),
      );

      expect((none as EnableRefused).reason, EnableRefusal.remoteHasNoHistory);
      expect(listing(b.folder), isEmpty);
    });

    test("a history whose identity is another vault's is refused", () async {
      // Another vault's branch pointing at this vault's history.
      final StableVaultId other = StableVaultId.generate();
      final g2.Repository r = g2.Repository.openBare(fixture.remote);
      try {
        g2.Reference.create(
          repo: r,
          name: 'refs/heads/vaults/${other.value}',
          target: g2.Oid.fromSHA(r, uploaded.binding.firstRevision!),
        );
      } finally {
        r.free();
      }
      final SyncDevice b = fixture.device('b');

      final EnableOutcome outcome = await download(b, id: other);

      expect((outcome as EnableRefused).reason, EnableRefusal.identityMismatch);
      expect(listing(b.folder), isEmpty);
      expect((await b.bindings.load()).bindings, isEmpty);
    });
  });

  test('a remote that cannot be reached is a transport refusal', () async {
    final SyncDevice a = fixture.device('a');
    writeText(a.folder, 'a.md', 'a\n');

    final EnableOutcome outcome = await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: p.join(fixture.root, 'no-such-remote.git'),
    );

    final EnableRefused refused = outcome as EnableRefused;
    expect(refused.reason, EnableRefusal.transport);
    expect(refused.failure, isNotNull);
    expect(listing(a.folder), <String>['a.md'], reason: 'no identity written');
  });

  test('history exists only through bindings: nothing Git-related is in a '
      'vault', () async {
    final SyncDevice a = fixture.device('a');
    writeText(a.folder, 'a.md', 'a\n');
    final SyncEnabled enabled = await upload(a);
    final SyncBackend backend = await a.backends.open(enabled.binding);
    addTearDown(backend.close);

    expect(await backend.revisionOf(enabled.binding.target), isA<Revision>());
    expect(listing(a.folder).where((String s) => s.contains('.git')), isEmpty);
  });
}
