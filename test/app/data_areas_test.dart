import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/app/data_areas.dart';
import 'package:plumo/core/write_gate.dart';
import 'package:plumo/features/data_root/application/data_root_manager.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/index/application/derive_indexed_note.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/index/data/vault_indexes.dart';
import 'package:plumo/features/index/domain/indexed_note.dart';
import 'package:plumo/features/links/application/link_offer_store.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/settings/data/json_app_settings_store.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';
import 'package:plumo/features/sync/data/json_sync_bindings.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/workspace/data/json_workspace_layout_store.dart';
import 'package:plumo/features/workspace/domain/workspace_snapshot.dart';

const VaultId _vault = VaultId('0123456789abcdef0123456789abcdef');
const String _binding = '6f1d2c3b-4a59-4e8d-9c7b-1a2b3c4d5e6f';
const StableVaultId _stable = StableVaultId(
  '0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10',
);

/// The existing stores over one root, as the composition root builds them.
final class _Stores {
  _Stores(this.root, this.layout)
    : registry = JsonVaultRegistry(File(at(root, layout.registry))),
      settings = JsonAppSettingsStore(File(at(root, layout.settings))),
      layouts = JsonWorkspaceLayoutStore(Directory(at(root, layout.workspace))),
      indexes = VaultIndexes(Directory(at(root, layout.indexes))),
      journals = FileLinkUpdateJournals(
        Directory(at(root, layout.linkJournals)),
      ),
      offers = FileLinkOfferStore(Directory(at(root, layout.linkOffers))),
      sync = JsonSyncBindings(Directory(at(root, layout.sync)));

  static String at(String root, String relative) =>
      resolveAreaPath(root, relative);

  final String root;
  final AreaLayout layout;
  final JsonVaultRegistry registry;
  final JsonAppSettingsStore settings;
  final JsonWorkspaceLayoutStore layouts;
  final VaultIndexes indexes;
  final FileLinkUpdateJournals journals;
  final FileLinkOfferStore offers;
  final JsonSyncBindings sync;

  DataRootManager manager() => DataRootManager(
    dataAreas(
      layout: layout,
      indexes: indexes,
      linkJournals: journals,
      linkOffers: offers,
      layouts: layouts,
      settings: settings,
      registry: registry,
      sync: sync,
    ),
  );

  /// One piece of data in every area, written by the stores themselves.
  Future<void> fill() async {
    await registry.save(<Vault>[
      const Vault(id: _vault, name: 'Garden', location: AppVaultLocation('G')),
    ]);
    await settings.save(AppSettings.defaults);
    await layouts.save(
      _vault,
      WorkspaceSnapshot(
        root: GroupSpec(<TabSpec>[TabSpec(VaultPath.parse('a.md'))]),
      ),
    );
    final Uint8List original = Uint8List.fromList(utf8.encode('[[A]]'));
    const List<TargetEdit> edits = <TargetEdit>[
      TargetEdit(start: 2, end: 3, oldTarget: 'A', newTarget: 'B'),
    ];
    await journals.save(
      LinkUpdateJournal(
        id: 'j1',
        vault: _vault.value,
        created: DateTime.utc(2026, 11, 28),
        description: 'Rename A to B',
        status: JournalStatus.applying,
        entries: <JournalEntry>[
          JournalEntry(
            path: VaultPath.parse('n.md'),
            original: original,
            edits: edits,
            updatedHash: hashOf(updatedBytesOf(original, edits)),
          ),
        ],
      ),
    );
    await offers.save(_vault.value, <PendingRelocation>[
      PendingRelocation(
        id: 'o1',
        created: DateTime.utc(2026, 11, 28),
        relocation: Relocation(
          from: VaultPath.parse('Plan.md'),
          to: VaultPath.parse('Roadmap.md'),
          notesBefore: <VaultPath>[VaultPath.parse('Plan.md')],
        ),
      ),
    ]);
    await _fillSync();
    final File database = File(
      p.join(at(root, layout.indexes), _vault.value, 'index.sqlite'),
    );
    database.parent.createSync(recursive: true);
    final SqliteIndexStore store = SqliteIndexStore.open(database);
    store.putAll(<IndexedNote>[
      deriveIndexedNote(
        VaultPath.parse('a.md'),
        utf8.encode('# A #tag'),
        modified: 1,
      ),
    ]);
    store.close();
  }

  /// A binding and its Git directory, with one recorded revision.
  Future<void> _fillSync() async {
    final Directory vault = Directory('$root-vault')..createSync();
    File(p.join(vault.path, 'a.md')).writeAsStringSync('a\n');
    const SyncBinding binding = SyncBinding(
      bindingId: _binding,
      vault: _vault,
      vaultId: _stable,
    );
    final GitVaultRepository repo = GitVaultRepository.create(
      gitDir: sync.gitDirOf(_binding),
      vaultRoot: vault.path,
      target: binding.target,
    );
    final Revision first;
    try {
      repo.stage(<String>['a.md']);
      first = repo.commitIndex(
        parents: <Revision>[],
        anchor: 'fill',
        message: CommitMessages.enableSync,
      );
      repo.advance(binding.target, expected: null, next: first);
      repo.deleteRef(GitRefs.anchor('fill'));
    } finally {
      repo.close();
    }
    vault.deleteSync(recursive: true);
    await sync.save(binding.copyWith(firstRevision: first.id));
  }
}

/// Every file under [root] with its bytes, to show a check changed nothing.
Map<String, List<int>> _snapshot(String root) => <String, List<int>>{
  for (final FileSystemEntity e in Directory(root).listSync(recursive: true))
    if (e is File) p.relative(e.path, from: root): e.readAsBytesSync(),
};

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('plumo_areas_'));
  tearDown(() => temp.deleteSync(recursive: true));

  String newRoot(String name) =>
      (Directory(p.join(temp.path, name))..createSync()).path;

  group('registration', () {
    test('every existing store has its area, in prepare order', () {
      final DataRootManager manager = _Stores(
        newRoot('r'),
        AreaLayout.dataRoot,
      ).manager();
      expect(manager.areas.map((DataArea a) => a.name), <String>[
        'sync',
        'indexes',
        'link-journals',
        'link-offers',
        'workspace',
        'settings',
        'vaults',
      ]);
      expect(manager.areas.map((DataArea a) => a.group).toSet(), <AreaGroup>{
        AreaGroup.rebuildable,
        AreaGroup.durable,
      });
      expect(manager.areas.first.name, 'sync', reason: 'its work stops first');
      expect(manager.areas[1].group, AreaGroup.rebuildable);
    });

    test('a data root has one folder per area', () {
      final DataRootManager manager = _Stores(
        newRoot('r'),
        AreaLayout.dataRoot,
      ).manager();
      expect(
        <String>[for (final DataArea a in manager.areas) ...a.paths],
        <String>[
          'sync',
          'indexes',
          'links/journals',
          'links/offers',
          'workspace',
          'settings/settings.json',
          'vaults/registry.json',
        ],
      );
    });

    test('Android keeps the paths it has today', () {
      // These are the paths lib/main.dart uses under app support.
      final DataRootManager manager = _Stores(
        newRoot('r'),
        AreaLayout.legacy,
      ).manager();
      expect(
        <String>[for (final DataArea a in manager.areas) ...a.paths],
        <String>[
          'sync',
          'indexes',
          'link_updates',
          'link_offers',
          'workspace',
          'settings.json',
          'vault_registry.json',
        ],
      );
    });
  });

  for (final AreaLayout layout in <AreaLayout>[
    AreaLayout.dataRoot,
    AreaLayout.legacy,
  ]) {
    final String which = layout == AreaLayout.dataRoot ? 'data root' : 'legacy';

    group('over real stores ($which layout)', () {
      test('an empty root is valid', () async {
        final String root = newRoot('empty');
        final RootValidation result = await _Stores(
          root,
          layout,
        ).manager().validate(root);
        expect(result.allowsSwitch, isTrue);
        expect(result.toRebuild, isEmpty);
        expect(Directory(root).listSync(), isEmpty, reason: 'nothing created');
      });

      test(
        'data written by the stores is valid, and checking reads only',
        () async {
          final String root = newRoot('full');
          final _Stores stores = _Stores(root, layout);
          await stores.fill();
          final Map<String, List<int>> before = _snapshot(root);
          final RootValidation result = await stores.manager().validate(root);
          expect(result.results.values, everyElement(isA<AreaValid>()));
          expect(_snapshot(root), before);
        },
      );

      test(
        'prepare closes every store; repeated, it changes nothing',
        () async {
          final String root = newRoot('closing');
          final _Stores stores = _Stores(root, layout);
          await stores.fill();
          final DataRootManager manager = stores.manager();
          expect(await manager.prepare(), isA<PrepareDone>());
          expect(await manager.prepare(), isA<PrepareDone>());
          final Map<String, List<int>> prepared = _snapshot(root);

          final Matcher closed = throwsA(isA<StoreClosedForMove>());
          await expectLater(stores.registry.save(<Vault>[]), closed);
          await expectLater(stores.settings.save(AppSettings.defaults), closed);
          await expectLater(
            stores.layouts.save(_vault, WorkspaceSnapshot.empty),
            closed,
          );
          await expectLater(stores.layouts.forget(_vault), closed);
          await expectLater(stores.journals.delete(_vault.value, 'j1'), closed);
          await expectLater(
            stores.offers.save(_vault.value, <PendingRelocation>[]),
            closed,
          );
          await expectLater(stores.indexes.forget(_vault), closed);
          await expectLater(
            stores.sync.save(
              const SyncBinding(
                bindingId: _binding,
                vault: _vault,
                vaultId: _stable,
              ),
            ),
            closed,
          );
          final Directory vault = Directory(p.join(temp.path, 'vault'))
            ..createSync();
          await expectLater(
            stores.indexes.open(
              _vault,
              vault.path,
              SerializedVaultStorage(LocalVaultStorage(vault.path)),
            ),
            closed,
          );
          // Housekeeping is skipped, not run.
          stores.offers.forget(_vault);
          stores.offers.sweep(<VaultId>{});
          stores.layouts.sweep(<VaultId>{});
          stores.indexes.sweep(<VaultId>{});
          await stores.indexes.reconcileAll();
          expect(_snapshot(root), prepared, reason: 'nothing written after');
        },
      );

      test(
        'a damaged durable record blocks the switch, and is left alone',
        () async {
          final Map<String, String> damage = <String, String>{
            'vaults': layout.registry,
            'settings': layout.settings,
            'workspace': p.posix.join(layout.workspace, '${_vault.value}.json'),
            'link-journals': p.posix.join(
              layout.linkJournals,
              _vault.value,
              'j1.json',
            ),
            'link-offers': p.posix.join(
              layout.linkOffers,
              '${_vault.value}.json',
            ),
            'sync': p.posix.join(layout.sync, '$_binding.binding.json'),
          };
          for (final MapEntry<String, String> e in damage.entries) {
            final String root = newRoot('damaged-${e.key}');
            final _Stores stores = _Stores(root, layout);
            await stores.fill();
            File(resolveAreaPath(root, e.value)).writeAsStringSync('{"vers');
            final Map<String, List<int>> before = _snapshot(root);
            final RootValidation result = await stores.manager().validate(root);
            expect(result.allowsSwitch, isFalse, reason: e.key);
            expect(result.blocking, <String>[e.key], reason: e.key);
            // Not set aside, quarantined, or repaired by the check.
            expect(_snapshot(root), before, reason: e.key);
          }
        },
      );

      test('a damaged index is rebuilt, never a reason to stop', () async {
        final String root = newRoot('index');
        final _Stores stores = _Stores(root, layout);
        await stores.fill();
        File(
          p.join(
            resolveAreaPath(root, layout.indexes),
            _vault.value,
            'index.sqlite',
          ),
        ).writeAsStringSync('not a database');
        final DataRootManager manager = stores.manager();
        final RootValidation result = await manager.validate(root);
        expect(result.allowsSwitch, isTrue);
        expect(result.toRebuild, <String>['indexes']);
        expect(await manager.discardRebuildable(root, result), <String>[
          'indexes',
        ]);
        expect(
          Directory(resolveAreaPath(root, layout.indexes)).existsSync(),
          isFalse,
        );
        // Every durable area is intact and still valid.
        final RootValidation after = await manager.validate(root);
        expect(after.results.values, everyElement(isA<AreaValid>()));
      });

      test('newer-version and set-aside files are not damage', () async {
        final String root = newRoot('kept');
        final _Stores stores = _Stores(root, layout);
        await stores.fill();
        File(resolveAreaPath(root, layout.settings))
            .writeAsStringSync('{"version": 99, "future": true}');
        File(
          p.join(
            resolveAreaPath(root, layout.workspace),
            '${_vault.value}.json.unreadable-20261128000000',
          ),
        ).writeAsStringSync('damaged, kept for inspection');
        File(
          p.join(
            resolveAreaPath(root, layout.linkOffers),
            '${_vault.value}.unreadable.20261128T000000Z.json',
          ),
        ).writeAsStringSync('damaged, kept');
        final RootValidation result = await stores.manager().validate(root);
        expect(result.results.values, everyElement(isA<AreaValid>()));
      });
    });
  }

  test('closing an index checkpoints its write-ahead log', () async {
    final String root = newRoot('wal');
    final File database = File(p.join(root, 'indexes', 'v', 'index.sqlite'));
    database.parent.createSync(recursive: true);
    final SqliteIndexStore store = SqliteIndexStore.open(database);
    store.putAll(<IndexedNote>[
      deriveIndexedNote(
        VaultPath.parse('a.md'),
        utf8.encode('# A'),
        modified: 1,
      ),
    ]);
    final File log = File('${database.path}-wal');
    expect(log.existsSync() && log.lengthSync() > 0, isTrue);
    store.close();
    expect(!log.existsSync() || log.lengthSync() == 0, isTrue);
    expect(
      await VaultIndexes.problemsIn(Directory(p.join(root, 'indexes'))),
      isEmpty,
    );

    // A log left behind uncheckpointed makes the index rebuildable.
    log.writeAsBytesSync(<int>[1, 2, 3]);
    expect(
      await VaultIndexes.problemsIn(Directory(p.join(root, 'indexes'))),
      contains('v'),
    );
  });
}
