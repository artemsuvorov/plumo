import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/notes/domain/editor_mode.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/workspace/domain/workspace_snapshot.dart';
import 'package:plumo/features/workspace/presentation/workspace_layout.dart';
import 'package:plumo/features/workspace/presentation/workspace_tabs.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// The tree as text: groups as [paths] with * on the active tab and !
/// on the active group; splits as H(...) or V(...).
String shape(WorkspaceLayout layout) {
  String describe(LayoutNode node) => switch (node) {
    GroupNode(:final WorkspaceTabs tabs) =>
      '${node.id == layout.activeGroup.id ? '!' : ''}[${tabs.tabs.map((NoteTab t) => '${t.id == tabs.active?.id ? '*' : ''}${t.path}').join(' ')}]',
    SplitNode(
      :final SplitAxis axis,
      :final LayoutNode first,
      :final LayoutNode second,
    ) =>
      '${axis == SplitAxis.horizontal ? 'H' : 'V'}(${describe(first)} ${describe(second)})',
  };
  return describe(layout.root);
}

void main() {
  late WorkspaceLayout layout;

  setUp(() => layout = WorkspaceLayout());
  tearDown(() => layout.dispose());

  test('starts as one empty group; notes open in it', () {
    expect(layout.isEmpty, isTrue);
    layout
      ..open(_p('a.md'))
      ..open(_p('b.md'));
    expect(shape(layout), '![a.md *b.md]');
  });

  test('splitting puts the active note beside or below, active', () {
    layout
      ..open(_p('a.md'))
      ..split(SplitAxis.horizontal);
    expect(shape(layout), 'H([*a.md] ![*a.md])');

    layout.split(SplitAxis.vertical, path: _p('b.md'));
    expect(shape(layout), 'H([*a.md] V([*a.md] ![*b.md]))');
  });

  test('a note may be open in two groups, but once per group', () {
    layout.open(_p('a.md'));
    layout.split(SplitAxis.horizontal);
    layout.open(_p('a.md'));

    expect(shape(layout), 'H([*a.md] ![*a.md])');
  });

  test('tab ids are unique across groups', () {
    final NoteTab first = layout.open(_p('a.md'));
    final NoteTab second = layout.split(SplitAxis.horizontal)!;

    expect(first.id, isNot(second.id));
    expect(layout.groupOf(second.id), same(layout.activeGroup));
  });

  test('closing the last tab of a group gives its space back', () {
    layout.open(_p('a.md'));
    final NoteTab beside = layout.split(
      SplitAxis.horizontal,
      path: _p('b.md'),
    )!;
    layout.split(SplitAxis.vertical, path: _p('c.md'));

    layout.closeTab(beside.id);

    expect(shape(layout), 'H([*a.md] ![*c.md])');
  });

  test('the last group stays when emptied', () {
    final NoteTab tab = layout.open(_p('a.md'));
    layout.closeTab(tab.id);

    expect(shape(layout), '![]');
  });

  test('closing the active group activates its sibling side', () {
    layout.open(_p('a.md'));
    final NoteTab right = layout.split(SplitAxis.horizontal, path: _p('b.md'))!;

    layout.closeTab(right.id);

    expect(shape(layout), '![*a.md]');
  });

  test('renames and deletions reach every group', () {
    layout.open(_p('Projects/a.md'));
    layout.split(SplitAxis.horizontal);
    layout.open(_p('b.md'));

    layout.retarget(_p('Projects'), _p('Archive'));
    expect(shape(layout), 'H([*Archive/a.md] ![Archive/a.md *b.md])');

    layout.removeWithin(_p('Archive'));
    expect(shape(layout), '![*b.md]');
  });

  test('ratios stay within bounds', () {
    layout.open(_p('a.md'));
    layout.split(SplitAxis.horizontal);
    final SplitNode split = layout.root as SplitNode;

    layout.setRatio(split.id, 0.01);
    expect(split.ratio, WorkspaceLayout.minRatio);
    layout.setRatio(split.id, 0.7);
    expect(split.ratio, 0.7);
  });

  test('a snapshot restores the same layout with modes', () {
    layout.open(_p('a.md'));
    layout.open(_p('b.md'));
    layout.split(SplitAxis.vertical, path: _p('c.md'));
    final SplitNode split = layout.root as SplitNode;
    layout.setRatio(split.id, 0.3);
    final List<NoteTab> all = <NoteTab>[
      for (final GroupNode g in layout.groups) ...g.tabs.tabs,
    ];

    final WorkspaceSnapshot saved = layout.snapshot(
      modeOf: (int id) => id == all.last.id ? EditorMode.reading : null,
      sidebarWidth: 300,
    );
    final WorkspaceLayout again = WorkspaceLayout();
    addTearDown(again.dispose);
    final Map<int, EditorMode> modes = again.restore(saved);

    expect(shape(again), 'V([a.md *b.md] ![*c.md])');
    expect((again.root as SplitNode).ratio, 0.3);
    expect(modes.values, <EditorMode>[EditorMode.reading]);
    expect(saved.sidebarWidth, 300);
  });

  test('a snapshot without notes that are gone drops their groups', () {
    final WorkspaceSnapshot saved = WorkspaceSnapshot(
      root: SplitSpec(
        SplitAxis.horizontal,
        0.4,
        GroupSpec(<TabSpec>[TabSpec(VaultPath.root)]),
        GroupSpec(<TabSpec>[TabSpec(VaultPath.root)], active: 0),
      ),
    );
    final WorkspaceSnapshot gone = saved.keeping((VaultPath p) => false);
    expect(gone.root, isA<GroupSpec>());
    expect((gone.root as GroupSpec).tabs, isEmpty);

    final WorkspaceSnapshot partly = WorkspaceSnapshot(
      root: SplitSpec(
        SplitAxis.horizontal,
        0.4,
        GroupSpec(<TabSpec>[TabSpec(_p('gone.md'))]),
        GroupSpec(<TabSpec>[
          TabSpec(_p('gone.md')),
          TabSpec(_p('kept.md')),
        ], active: 1),
      ),
    ).keeping((VaultPath p) => p == _p('kept.md'));
    final GroupSpec left = partly.root as GroupSpec;
    expect(left.tabs.single.path, _p('kept.md'));
    expect(left.active, 0);
  });
}
