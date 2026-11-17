import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/workspace/presentation/workspace_tabs.dart';

VaultPath _p(String path) => VaultPath.parse(path);

void main() {
  late WorkspaceTabs tabs;

  setUp(() => tabs = WorkspaceTabs());
  tearDown(() => tabs.dispose());

  List<String> shown() => <String>[
    for (final NoteTab tab in tabs.tabs)
      tab.id == tabs.active?.id ? '[${tab.path}]' : tab.path.toString(),
  ];

  test('opening adds a tab after the active one and activates it', () {
    tabs.open(_p('a.md'));
    tabs.open(_p('b.md'));
    tabs.activate(tabs.tabs.first.id);
    tabs.open(_p('c.md'));

    expect(shown(), <String>['a.md', '[c.md]', 'b.md']);
  });

  test('a note already open is activated, not opened twice', () {
    final NoteTab a = tabs.open(_p('a.md'));
    tabs.open(_p('b.md'));

    expect(tabs.open(_p('a.md')).id, a.id);
    expect(shown(), <String>['[a.md]', 'b.md']);
  });

  test('closing activates the tab to the right, else the left', () {
    tabs
      ..open(_p('a.md'))
      ..open(_p('b.md'))
      ..open(_p('c.md'));
    tabs.activate(tabs.tabs[1].id);

    tabs.close(tabs.active!.id);
    expect(shown(), <String>['a.md', '[c.md]']);

    tabs.close(tabs.active!.id);
    expect(shown(), <String>['[a.md]']);

    tabs.close(tabs.active!.id);
    expect(tabs.isEmpty, isTrue);
    expect(tabs.active, isNull);
  });

  test('closing an inactive tab keeps the active one', () {
    tabs
      ..open(_p('a.md'))
      ..open(_p('b.md'));

    tabs.close(tabs.tabs.first.id);

    expect(shown(), <String>['[b.md]']);
  });

  test('closed notes reopen last first, skipping ones open again', () {
    tabs
      ..open(_p('a.md'))
      ..open(_p('b.md'))
      ..open(_p('c.md'));
    tabs.close(tabs.tabFor(_p('a.md'))!.id);
    tabs.close(tabs.tabFor(_p('b.md'))!.id);
    tabs.open(_p('b.md'));

    expect(tabs.reopenClosed()!.path, _p('a.md'));
    expect(tabs.reopenClosed(), isNull);
    expect(tabs.canReopen, isFalse);
  });

  test('cycling wraps around both ways', () {
    tabs
      ..open(_p('a.md'))
      ..open(_p('b.md'))
      ..open(_p('c.md'));

    tabs.cycle();
    expect(tabs.active!.path, _p('a.md'));
    tabs.cycle(-1);
    expect(tabs.active!.path, _p('c.md'));
  });

  test('a tab moves to another position', () {
    tabs
      ..open(_p('a.md'))
      ..open(_p('b.md'))
      ..open(_p('c.md'));

    tabs.move(tabs.tabFor(_p('c.md'))!.id, 0);
    expect(shown(), <String>['[c.md]', 'a.md', 'b.md']);

    tabs.move(tabs.tabFor(_p('c.md'))!.id, 99);
    expect(shown(), <String>['a.md', 'b.md', '[c.md]']);
  });

  test('renames and moves are followed, by open and closed notes', () {
    final NoteTab deep = tabs.open(_p('Projects/Deep/n.md'));
    tabs
      ..open(_p('Projects/m.md'))
      ..open(_p('other.md'));
    tabs.close(tabs.tabFor(_p('Projects/m.md'))!.id);

    tabs.retarget(_p('Projects'), _p('Archive/Work'));

    expect(tabs.tabFor(_p('Archive/Work/Deep/n.md'))!.id, deep.id);
    expect(tabs.tabFor(_p('other.md')), isNotNull);
    expect(tabs.reopenClosed()!.path, _p('Archive/Work/m.md'));
  });

  test('deleted notes lose their tabs and are not reopened', () {
    tabs
      ..open(_p('keep.md'))
      ..open(_p('Projects/a.md'))
      ..open(_p('Projects/b.md'));
    tabs.close(tabs.tabFor(_p('Projects/b.md'))!.id);

    tabs.removeWithin(_p('Projects'));

    expect(shown(), <String>['[keep.md]']);
    expect(tabs.reopenClosed(), isNull);
  });

  test('a tab keeps its id across a rename', () {
    final NoteTab tab = tabs.open(_p('a.md'));

    tabs.retarget(_p('a.md'), _p('b.md'));

    expect(tabs.active!.id, tab.id);
    expect(tabs.active!.path, _p('b.md'));
  });
}
