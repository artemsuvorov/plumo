import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_safety.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/data/sync_area.dart';
import 'package:plumo/features/sync/domain/mass_deletion.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncBinding binding;

  setUp(() async {
    fixture = SyncFixture(tempFolder('safety').path);
    a = fixture.device('a');
    for (int i = 0; i < 4; i++) {
      writeText(a.folder, 'n$i.md', 'note $i\n');
    }
    final EnableOutcome outcome = await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    );
    binding = (outcome as SyncEnabled).binding;
  });

  /// A copy of the vault folder, `.plumo/` and all, as a file manager makes.
  String copyFolder(String to) {
    final String target = p.join(fixture.root, to);
    for (final String path in listing(a.folder)) {
      final File f = File(p.join(a.folder, path));
      if (f.statSync().type == FileSystemEntityType.file) {
        writeBytes(target, path, f.readAsBytesSync());
      }
    }
    return target;
  }

  group('readiness', () {
    test('the bound folder is ready', () async {
      expect(await a.safety.readiness(binding), isA<BindingReady>());
    });

    test(
      'a missing folder, or a vault no longer registered, is missing',
      () async {
        Directory(a.folder).deleteSync(recursive: true);
        expect(await a.safety.readiness(binding), isA<BindingFolderMissing>());

        a.unregister(a.vault.id);
        expect(await a.safety.readiness(binding), isA<BindingFolderMissing>());
      },
    );

    test('a folder with another identity is not the synced vault', () async {
      await writeVaultIdentity(
        a.storage,
        VaultIdentity(StableVaultId.generate()),
      );

      final BindingReadiness r = await a.safety.readiness(binding);
      expect((r as BindingNotTheVault).found, isA<IdentityFound>());
    });
  });

  group('two folders with one identity', () {
    test('neither syncs until one is made independent', () async {
      final VaultId copy = a.register(copyFolder('Copy'));

      final BindingReadiness r = await a.safety.readiness(binding);
      expect(
        (r as BindingDuplicated).vaults,
        unorderedEquals(<VaultId>[a.vault.id, copy]),
      );

      final Map<String, List<int>> before = <String, List<int>>{
        for (final String path in listing(a.folders[copy]!))
          if (path.endsWith('.md'))
            path: File(p.join(a.folders[copy]!, path)).readAsBytesSync(),
      };
      final StableVaultId fresh = await a.safety.makeIndependent(copy);

      expect(fresh, isNot(binding.vaultId));
      final IdentityRead read = await readVaultIdentity(a.storageOf(copy)!);
      expect((read as IdentityFound).identity.vaultId, fresh);
      for (final MapEntry<String, List<int>> e in before.entries) {
        expect(
          File(p.join(a.folders[copy]!, e.key)).readAsBytesSync(),
          e.value,
          reason: 'only .plumo/vault.json changes',
        );
      }
      expect(await a.safety.readiness(binding), isA<BindingReady>());
    });

    test('the bound folder is relinked, never made independent', () async {
      await expectLater(a.safety.makeIndependent(a.vault.id), throwsStateError);
    });
  });

  group('relink', () {
    /// The vault folder moved: the old one is gone, the new one registered.
    VaultId moved() {
      final String to = p.join(fixture.root, 'Moved');
      Directory(a.folder).renameSync(to);
      a.unregister(a.vault.id);
      return a.register(to);
    }

    test('a moved vault relinks and syncs on', () async {
      final VaultId now = moved();
      expect(await a.safety.readiness(binding), isA<BindingFolderMissing>());

      final RelinkCheck check = await a.safety.previewRelink(binding, now);
      final RelinkPreview preview = check as RelinkPreview;
      expect(preview.added, isEmpty);
      expect(preview.changed, isEmpty);
      expect(preview.missing, isEmpty);
      expect(preview.massDeletion, isNull);

      final SyncBinding relinked = await a.safety.relink(preview);
      expect(relinked.vault, now);
      expect((await a.bindings.load()).bindings, <SyncBinding>[relinked]);
      expect(await a.safety.readiness(relinked), isA<BindingReady>());
    });

    test('the preview shows what sync would see', () async {
      final VaultId now = moved();
      final String folder = a.folders[now]!;
      writeText(folder, 'n0.md', 'edited\n');
      writeText(folder, 'new.md', 'new\n');
      deleteFile(folder, 'n1.md');

      final RelinkPreview preview =
          await a.safety.previewRelink(binding, now) as RelinkPreview;

      expect(preview.added, <String>['new.md']);
      expect(preview.changed, <String>['n0.md']);
      expect(preview.missing, <String>['n1.md']);
      expect(preview.massDeletion, isNull);
    });

    test(
      'more than half of the notes missing needs explicit confirmation',
      () async {
        final VaultId now = moved();
        for (final String n in <String>['n0.md', 'n1.md', 'n2.md']) {
          deleteFile(a.folders[now]!, n);
        }

        final RelinkPreview preview =
            await a.safety.previewRelink(binding, now) as RelinkPreview;

        expect(preview.massDeletion!.deleted, <String>[
          'n0.md',
          'n1.md',
          'n2.md',
        ]);
        expect(preview.massDeletion!.tracked, 4);
        await expectLater(a.safety.relink(preview), throwsStateError);
        expect((await a.bindings.load()).bindings.single.vault, a.vault.id);
        final SyncBinding relinked = await a.safety.relink(
          preview,
          confirmedDeletion: true,
        );
        expect(relinked.vault, now);
      },
    );

    test(
      'a folder of another vault, or one already bound, is refused',
      () async {
        final VaultId other = a.register(p.join(fixture.root, 'Other'));
        Directory(a.folders[other]!).createSync();
        await writeVaultIdentity(
          a.storageOf(other)!,
          VaultIdentity(StableVaultId.generate()),
        );
        expect(
          ((await a.safety.previewRelink(
            binding,
            other,
          )) as RelinkRefused).reason,
          RelinkRefusal.notThisVault,
        );

        final VaultId copy = a.register(copyFolder('Copy'));
        await a.bindings.save(
          SyncBinding(
            bindingId: StableVaultId.generate().value,
            vault: copy,
            vaultId: binding.vaultId,
          ),
        );
        expect(
          ((await a.safety.previewRelink(
            binding,
            copy,
          )) as RelinkRefused).reason,
          RelinkRefusal.alreadyBound,
        );
      },
    );
  });

  group('history', () {
    test('an untouched history is intact', () async {
      expect(await a.safety.history(binding), isA<HistoryIntact>());
    });

    test(
      'a history replaced by a new one is reset, never a normal sync',
      () async {
        final String gitDir = a.bindings.gitDirOf(binding.bindingId);
        Directory(gitDir).deleteSync(recursive: true);
        // A new, empty history at the same place, as a reinstall might leave.
        final SyncBinding fresh = SyncBinding(
          bindingId: binding.bindingId,
          vault: binding.vault,
          vaultId: binding.vaultId,
        );
        await (await a.backends.create(fresh)).close();

        final HistoryState state = await a.safety.history(binding);
        expect(state, isA<HistoryReset>());
      },
    );

    test('a corrupt history is set aside, never deleted, and the area stays '
        'valid', () async {
      final String gitDir = a.bindings.gitDirOf(binding.bindingId);
      File(p.join(gitDir, 'HEAD')).writeAsStringSync('garbage');

      final HistoryState state = await a.safety.history(binding);
      expect(state, isA<HistoryCorrupt>());

      final SyncBinding aside = await a.safety.setAsideCorrupt(binding);
      expect(Directory(gitDir).existsSync(), isFalse);
      final Directory kept = Directory(
        p.join(a.bindings.folder.path, aside.historySetAside),
      );
      expect(kept.existsSync(), isTrue);
      expect(File(p.join(kept.path, 'HEAD')).readAsStringSync(), 'garbage');
      // Repeated after a crash before the binding was saved: the same name.
      expect(
        (await a.safety.setAsideCorrupt(binding)).historySetAside,
        aside.historySetAside,
      );
      final AreaValidation v = await SyncArea(
        a.bindings,
        path: 'sync',
      ).validate(p.dirname(a.bindings.folder.path));
      expect(v, isA<AreaValid>());
    });

    // Found by CI (2026-11-30): two set aside within one second shared a
    // name, and the second rename failed on Linux.
    test('a history set aside again keeps both copies, each whole', () async {
      final String gitDir = a.bindings.gitDirOf(binding.bindingId);
      File(p.join(gitDir, 'HEAD')).writeAsStringSync('first');
      final String first = await a.backends.setAside(binding);
      Directory(gitDir).createSync();
      File(p.join(gitDir, 'HEAD')).writeAsStringSync('second');
      final String second = await a.backends.setAside(binding);
      expect(second, isNot(first));
      String head(String name) =>
          File(p.join(a.bindings.folder.path, name, 'HEAD')).readAsStringSync();
      expect(head(first), 'first');
      expect(head(second), 'second');
    });
  });

  group('renames under the mass-deletion guard (F8)', () {
    test('exact content at an added note is a rename, matched one to one', () {
      expect(
        movedNotes(
          deleted: <String, String>{'a.md': 'x', 'b.md': 'x', 'c.md': 'y'},
          added: <String, String>{'Work/a.md': 'x', 'Work/c.md': 'z'},
        ),
        <String>{'a.md'},
        reason: 'one copy of x accounts for one deleted x; z is not y',
      );
    });

    test('a note renamed to a file that is not a note is no rename', () {
      expect(
        movedNotes(
          deleted: <String, String>{'a.md': 'x'},
          added: <String, String>{'a.txt': 'x'},
        ),
        isEmpty,
      );
    });

    test('renamed notes do not count; real deletions still do', () {
      final List<String> tracked = <String>['a.md', 'b.md', 'c.md', 'd.md'];
      expect(
        massDeletionOf(
          tracked: tracked,
          deleted: <String>['a.md', 'b.md', 'c.md'],
          moved: <String>{'a.md', 'b.md', 'c.md'},
        ),
        isNull,
      );
      expect(
        massDeletionOf(
          tracked: <String>['a.md', 'b.md', 'c.md'],
          deleted: <String>['a.md', 'b.md', 'c.md'],
          moved: <String>{'a.md'},
        )!.deleted,
        <String>['b.md', 'c.md'],
      );
    });
  });

  group('the mass-deletion guard', () {
    test('asks when more than half of the notes go, whatever the size', () {
      expect(
        massDeletionOf(tracked: <String>['a.md'], deleted: <String>['a.md']),
        isNotNull,
      );
      expect(
        massDeletionOf(
          tracked: <String>['a.md', 'b.md'],
          deleted: <String>['a.md'],
        ),
        isNull,
        reason: 'half is not more than half',
      );
      expect(
        massDeletionOf(
          tracked: <String>['a.md', 'b.md', 'c.md'],
          deleted: <String>['a.md', 'b.md'],
        )!.deleted,
        <String>['a.md', 'b.md'],
      );
    });

    test('counts notes only, never .plumo/', () {
      expect(
        massDeletionOf(
          tracked: <String>['a.md', 'b.md', '.plumo/vault.json'],
          deleted: <String>['.plumo/vault.json', 'a.md'],
        ),
        isNull,
      );
    });
  });
}
