import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/sync/application/conflict_state.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/sync/presentation/vault_marks.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/plumo_test_theme.dart';
import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

/// The marks of a vault's files (M6, slice 11; ADR-018, section 6): "in
/// conflict" on the note, "other version" on its copy, the banner in the
/// editor, and the files that stay on this device, counted.
void main() {
  final ConflictWrites both = conflictWritesOf(
    vaultId: '0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10',
    kind: ConflictKind.bothModified,
    basePath: 'Plan.md',
    baseBytes: _b('base\n'),
    a: (op: SideOp.modified, path: 'Plan.md', bytes: _b('mine\n')),
    b: (op: SideOp.modified, path: 'Plan.md', bytes: _b('theirs\n')),
  );
  final ConflictState state = ConflictState(
    records: <ConflictRecord>[both.record],
    resolved: const <String>{},
  );

  Future<VaultMarksController> pump(
    WidgetTester tester,
    Widget child, {
    VaultSync? sync,
  }) async {
    final VaultMarksController marks = VaultMarksController()
      ..show(load: () async => state, sync: sync);
    addTearDown(marks.dispose);
    await tester.pumpWidget(
      VaultMarks(
        marks: marks,
        child: MaterialApp(
          theme: plumoTestTheme,
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pump();
    return marks;
  }

  testWidgets('the note and its copy are marked; another note is not', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      Column(
        children: <Widget>[
          PathMarks(path: VaultPath.parse('Plan.md')),
          PathMarks(path: VaultPath.parse(both.record.copy!.path!)),
          PathMarks(path: VaultPath.parse('Other.md')),
        ],
      ),
    );

    expect(find.text('in conflict'), findsOneWidget);
    expect(find.text('other version'), findsOneWidget);
  });

  testWidgets('the editor banner offers Resolve and says the note stays '
      'editable', (WidgetTester tester) async {
    await pump(tester, NoteConflictBanner(path: VaultPath.parse('Plan.md')));

    expect(find.textContaining('You can keep editing'), findsOneWidget);
    expect(find.text('Resolve'), findsOneWidget);
  });

  testWidgets('no banner on an ordinary note', (WidgetTester tester) async {
    await pump(tester, NoteConflictBanner(path: VaultPath.parse('Other.md')));

    expect(find.text('Resolve'), findsNothing);
  });

  group('in a bound vault', () {
    late SyncDevice a;
    late VaultSync sync;

    setUp(() {
      final SyncFixture fixture = SyncFixture(tempFolder('marks').path);
      a = fixture.device('a');
      sync = VaultSync(
        vault: a.vault.id,
        bindings: a.bindings,
        records: a.records,
        step: a.step,
        storage: a.storage,
        hooks: a.hooks,
      );
    });

    test('files other than notes are counted as staying here', () async {
      writeText(a.folder, 'Plan.md', 'plan\n');
      writeText(a.folder, 'image.png', 'png');
      writeText(a.folder, 'Docs/report.pdf', 'pdf');
      writeText(a.folder, '.plumo/vault.json', '{}');

      expect(await sync.localOnlyFiles(), 2);
    });
  });
}
