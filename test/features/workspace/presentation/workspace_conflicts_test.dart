import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/workspace/presentation/folder_tree_view.dart';

import '../../../support/vault_fakes.dart';

Finder _mark(String label) =>
    find.byWidgetPredicate((Widget w) => w is Icon && w.semanticLabel == label);

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

/// Conflict marks in the workspace (M6, slice 11; ADR-018, section 6), on a
/// device that did not detect the conflict and does not sync the vault:
/// the tree marks the note and its copy, and the note cannot be deleted.
void main() {
  testWidgets('a vault holding conflict data marks the note and its copy, '
      'and refuses to delete the note', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fakes = fakeVaultService();
    final Vault vault = await fakes.service.createVault('Work');
    await fakes.service.openVault(vault.id);
    final FakeVaultStorage disk = fakes.locations.folder(vault.location);
    final ConflictWrites w = conflictWritesOf(
      vaultId: '0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10',
      kind: ConflictKind.bothModified,
      basePath: 'Plan.md',
      baseBytes: _b('base\n'),
      a: (op: SideOp.modified, path: 'Plan.md', bytes: _b('mine\n')),
      b: (op: SideOp.modified, path: 'Plan.md', bytes: _b('theirs\n')),
    );
    disk
      ..addFile('Plan.md', utf8.decode(w.placedBytes))
      ..addFile(w.record.copy!.path!, utf8.decode(w.copyBytes!))
      ..addFile(
        recordPathOf(w.record.conflictId),
        utf8.decode(w.record.encode()),
      );

    await tester.pumpWidget(
      PlumoApp(vaultService: fakes.service, layout: AppLayout.workspace),
    );
    await tester.pumpAndSettle();

    final Finder tree = find.byType(FolderTreeView);
    expect(
      find.descendant(of: tree, matching: _mark('in conflict')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tree, matching: _mark('conflict copy')),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Actions for Plan.md'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    if (find.text('Delete').evaluate().isNotEmpty) {
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
    }

    expect(find.text('Resolve the conflict first.'), findsOneWidget);
    expect(disk.files.keys.map((p) => p.toString()), contains('Plan.md'));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
