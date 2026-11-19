import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/notes/domain/editor_mode.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/workspace/data/json_workspace_layout_store.dart';
import 'package:plumo/features/workspace/domain/workspace_layout_store.dart';
import 'package:plumo/features/workspace/domain/workspace_snapshot.dart';

VaultPath _p(String path) => VaultPath.parse(path);

void main() {
  const VaultId vault = VaultId('0123abcd');
  late Directory dir;
  late JsonWorkspaceLayoutStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('plumo_layout_');
    store = JsonWorkspaceLayoutStore(
      Directory(p.join(dir.path, 'workspace')),
      clock: () => DateTime.utc(2026, 11, 17, 9, 0, 0),
    );
  });

  tearDown(() => dir.delete(recursive: true));

  File fileOf(VaultId id) =>
      File(p.join(dir.path, 'workspace', '${id.value}.json'));

  List<String> files() =>
      Directory(p.join(dir.path, 'workspace'))
          .listSync()
          .map((FileSystemEntity e) => p.basename(e.path))
          .toList()
        ..sort();

  WorkspaceSnapshot sample() => WorkspaceSnapshot(
    root: SplitSpec(
      SplitAxis.horizontal,
      0.4,
      GroupSpec(<TabSpec>[
        TabSpec(_p('Projects/Plan.md'), mode: EditorMode.source),
        TabSpec(_p('Ideas.md')),
      ], active: 1),
      SplitSpec(
        SplitAxis.vertical,
        0.7,
        GroupSpec(<TabSpec>[
          TabSpec(_p('Projects/Plan.md'), mode: EditorMode.reading),
        ]),
        GroupSpec(<TabSpec>[TabSpec(_p('Journal/Today.md'))]),
      ),
    ),
    activeGroup: 2,
    sidebarWidth: 300,
    sidebarVisible: false,
    panelWidth: 340,
    panelVisible: true,
  );

  test('nothing saved gives no snapshot and no problem', () async {
    final LayoutLoad loaded = await store.load(vault);

    expect(loaded.snapshot, isNull);
    expect(loaded.problem, isNull);
  });

  test('a saved layout comes back the same', () async {
    await store.save(vault, sample());

    final WorkspaceSnapshot back = (await JsonWorkspaceLayoutStore(
      Directory(p.join(dir.path, 'workspace')),
    ).load(vault)).snapshot!;

    final SplitSpec root = back.root as SplitSpec;
    expect(root.axis, SplitAxis.horizontal);
    expect(root.ratio, 0.4);
    final GroupSpec left = root.first as GroupSpec;
    expect(left.tabs.map((TabSpec t) => t.path), <VaultPath>[
      _p('Projects/Plan.md'),
      _p('Ideas.md'),
    ]);
    expect(left.tabs.first.mode, EditorMode.source);
    expect(left.tabs.last.mode, isNull);
    expect(left.active, 1);
    final SplitSpec right = root.second as SplitSpec;
    expect(right.axis, SplitAxis.vertical);
    expect(right.ratio, 0.7);
    expect(back.activeGroup, 2);
    expect(back.sidebarWidth, 300);
    expect(back.sidebarVisible, isFalse);
    expect(back.panelWidth, 340);
    expect(back.panelVisible, isTrue);
    expect(files(), <String>['${vault.value}.json'], reason: 'no temp files');
  });

  test(
    'a layout saved before the backlinks panel opens with it hidden',
    () async {
      Directory(p.join(dir.path, 'workspace')).createSync(recursive: true);
      fileOf(vault).writeAsStringSync(
        '{"version": 1, "sidebar": {"visible": true}, "activeGroup": 0, '
        '"root": {"type": "group", "tabs": [], "active": 0}}',
      );

      final WorkspaceSnapshot back = (await store.load(vault)).snapshot!;

      expect(back.panelVisible, isFalse);
      expect(back.panelWidth, isNull);
    },
  );

  test('each vault has its own layout', () async {
    await store.save(vault, sample());

    expect((await store.load(const VaultId('ffff'))).snapshot, isNull);
  });

  test('the file names vault paths, never filesystem paths', () async {
    await store.save(vault, sample());

    final String text = await fileOf(vault).readAsString();
    expect(text, contains('"Projects/Plan.md"'));
    expect(text, isNot(contains(dir.path)));
    expect(jsonDecode(text)['version'], JsonWorkspaceLayoutStore.formatVersion);
  });

  for (final (String name, String content) in <(String, String)>[
    ('not JSON', '{"version": 1, "root": '),
    ('the wrong shape', '[1, 2]'),
    ('an unknown part', '{"version": 1, "root": {"type": "window"}}'),
    (
      'a path leaving the vault',
      '{"version": 1, "root": {"type": "group", "tabs": [{"path": "../x.md"}]}}',
    ),
    (
      'a ratio out of range',
      '{"version": 1, "root": {"type": "split", "axis": "horizontal", '
          '"ratio": 3, "first": {"type": "group", "tabs": []}, '
          '"second": {"type": "group", "tabs": []}}}',
    ),
  ]) {
    test('a damaged file ($name) is set aside, never overwritten', () async {
      await Directory(p.join(dir.path, 'workspace')).create();
      await fileOf(vault).writeAsString(content);

      final LayoutLoad loaded = await store.load(vault);

      expect(loaded.snapshot, isNull);
      expect(loaded.problem, contains('damaged'));
      final String aside = '${vault.value}.json.unreadable-20261117090000';
      expect(files(), <String>[aside]);
      expect(
        await File(p.join(dir.path, 'workspace', aside)).readAsString(),
        content,
      );

      await store.save(vault, sample());
      expect((await store.load(vault)).snapshot, isNotNull);
    });
  }

  test('a layout from a newer version is kept and not written', () async {
    await Directory(p.join(dir.path, 'workspace')).create();
    const String newer = '{"version": 9, "root": {"type": "future"}}';
    await fileOf(vault).writeAsString(newer);

    final LayoutLoad loaded = await store.load(vault);

    expect(loaded.snapshot, isNull);
    expect(loaded.problem, contains('newer version'));
    await expectLater(
      store.save(vault, sample()),
      throwsA(isA<LayoutNotSaved>()),
    );
    expect(await fileOf(vault).readAsString(), newer);
  });

  test('an unknown mode falls back for that tab only', () async {
    await Directory(p.join(dir.path, 'workspace')).create();
    await fileOf(vault).writeAsString(
      '{"version": 1, "root": {"type": "group", "tabs": '
      '[{"path": "a.md", "mode": "zen"}]}}',
    );

    final WorkspaceSnapshot snapshot = (await store.load(vault)).snapshot!;

    final TabSpec tab = (snapshot.root as GroupSpec).tabs.single;
    expect(tab.path, _p('a.md'));
    expect(tab.mode, isNull);
    expect(snapshot.sidebarVisible, isTrue, reason: 'default when missing');
  });

  test('a failed write is reported', () async {
    // A file where the folder should be makes creating it fail.
    await File(p.join(dir.path, 'workspace')).writeAsString('x');

    await expectLater(
      store.save(vault, sample()),
      throwsA(isA<LayoutNotSaved>()),
    );
  });

  test('forgetting a vault deletes its layout and set-aside copies', () async {
    const VaultId other = VaultId('9999ffff');
    await store.save(vault, sample());
    await store.save(other, sample());
    File('${fileOf(vault).path}.unreadable-20261117').writeAsStringSync('x');

    await store.forget(vault);

    expect(files(), <String>['${other.value}.json']);
  });

  test('layouts of vaults that are no longer known are swept', () async {
    const VaultId other = VaultId('9999ffff');
    await store.save(vault, sample());
    await store.save(other, sample());

    store.sweep(<VaultId>{vault});

    expect(files(), <String>['${vault.value}.json']);
  });
}
