import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/link_updater.dart';
import 'package:plumo/features/links/presentation/link_update_views.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/memory_link_update_journals.dart';
import '../../../support/plumo_test_theme.dart';
import '../../../support/vault_fakes.dart';

final class _Crash implements Exception {}

String? _rename(VaultPath note, LocatedWikiLink link) =>
    switch (link.parts.target) {
      'Plan' => 'Roadmap',
      _ => null,
    };

void main() {
  late FakeVaultStorage disk;
  late MemoryLinkUpdateJournals journals;

  LinkUpdater updater({LinkUpdateCheckpoint? checkpoint}) => LinkUpdater(
    storage: SerializedVaultStorage(disk),
    journals: journals,
    vault: 'v1',
    checkpoint: checkpoint,
    newId: () => 'u1',
  );

  void givenVault() {
    disk = FakeVaultStorage()
      ..addFile('a.md', '[[Plan]] a\n')
      ..addFile('b.md', 'b [[Plan|p]]\n')
      ..addFile('c.md', '`[[Plan]]` [[Plan.md]]\n');
    journals = MemoryLinkUpdateJournals();
  }

  Future<LinkUpdatePlan> plan() => updater().plan(
    description: 'Rename Plan to Roadmap',
    notes: <VaultPath>[
      VaultPath.parse('a.md'),
      VaultPath.parse('b.md'),
      VaultPath.parse('c.md'),
    ],
    newTargetOf: _rename,
  );

  /// An update stopped after a.md was written.
  Future<void> interrupted() async {
    final LinkUpdatePlan planned = await plan();
    await expectLater(
      updater(
        checkpoint: (String step) async {
          if (step == 'note:a.md:done') {
            throw _Crash();
          }
        },
      ).apply(planned),
      throwsA(isA<_Crash>()),
    );
  }

  Future<void> showNotice(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Scaffold(body: LinkUpdateNotice(updater: updater())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('nothing is shown without a pending update', (tester) async {
    givenVault();
    await showNotice(tester);
    expect(find.text('Review'), findsNothing);
  });

  testWidgets('an interrupted update is offered, finished, then undone and '
      'dismissed', (tester) async {
    givenVault();
    await interrupted();
    await showNotice(tester);

    expect(find.textContaining('was interrupted'), findsOne);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Rename Plan to Roadmap'), findsOne);
    expect(find.text('New links'), findsOne, reason: 'a.md');
    expect(find.text('Old links'), findsOne, reason: 'b.md');

    await tester.tap(find.text('Finish'));
    await tester.pumpAndSettle();
    expect(find.text('Links updated'), findsOne);
    expect(find.text('Already updated'), findsOne);
    expect(find.text('Updated'), findsOne);
    expect(disk.textOf('b.md'), 'b [[Roadmap|p]]\n');
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    expect(find.text('A link update can still be undone.'), findsOne);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Link update undone'), findsOne);
    expect(disk.textOf('a.md'), '[[Plan]] a\n');
    expect(disk.textOf('b.md'), 'b [[Plan|p]]\n');
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // Undone: every note has its old content, so nothing is lost by
    // dismissing and no confirmation is needed.
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    expect(find.text('Review'), findsNothing);
    expect(journals.stored['v1'], isEmpty);
  });

  testWidgets('keeping the notes as they are asks first', (tester) async {
    givenVault();
    await interrupted();
    await showNotice(tester);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Keep notes as they are'));
    await tester.pumpAndSettle();
    expect(find.textContaining('forgets the old contents'), findsOne);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(journals.stored['v1'], hasLength(1));

    await tester.tap(find.text('Keep notes as they are'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep as they are'));
    await tester.pumpAndSettle();

    expect(journals.stored['v1'], isEmpty);
    expect(find.text('Review'), findsNothing);
    expect(disk.textOf('a.md'), '[[Roadmap]] a\n', reason: 'not changed');
    expect(disk.textOf('b.md'), 'b [[Plan|p]]\n');
  });

  testWidgets('a note changed since is shown and left alone', (tester) async {
    givenVault();
    await interrupted();
    disk.files[VaultPath.parse('b.md')] = disk.files[VaultPath.parse('a.md')]!;
    await showNotice(tester);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Changed since; left alone'), findsOne);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('1 note was not restored'), findsOne);
    expect(disk.textOf('b.md'), '[[Roadmap]] a\n');
  });

  testWidgets('an unreadable record is explained and moved aside, unchanged', (
    tester,
  ) async {
    givenVault();
    journals.stored['v1'] = <String, String>{'u9': '{"format":1'};
    await showNotice(tester);

    expect(find.textContaining('cannot be read'), findsOne);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Finish'), findsNothing);
    expect(find.text('Undo'), findsNothing);
    expect(find.textContaining('it is never deleted'), findsOne);

    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(journals.stored['v1'], hasLength(1), reason: 'cancelled');

    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move aside'));
    await tester.pumpAndSettle();

    expect(find.text('Record moved aside'), findsOne);
    expect(find.textContaining('quarantine/v1/u9'), findsOne);
    expect(journals.stored['v1'], isEmpty);
    expect(journals.quarantined['v1'], <String, String>{'u9': '{"format":1'});
    expect(disk.writeCount, 0);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Review'), findsNothing);
  });

  testWidgets('the preview lists every link and the notes left out', (
    tester,
  ) async {
    givenVault();
    disk.addFile('d.md', '[[Plan]]');
    disk.files[VaultPath.parse('d.md')] = Uint8List.fromList(<int>[0xFF]);
    final LinkUpdatePlan planned = await updater().plan(
      description: 'Rename Plan to Roadmap',
      notes: <VaultPath>[
        VaultPath.parse('a.md'),
        VaultPath.parse('b.md'),
        VaultPath.parse('d.md'),
      ],
      newTargetOf: _rename,
    );
    bool? confirmed;
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () async =>
                confirmed = await confirmLinkUpdate(context, planned),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();

    expect(find.text('Update 2 links in 2 notes?'), findsOne);
    expect(
      find.bySemanticsLabel('Line 1: [[Plan]] becomes [[Roadmap]]'),
      findsOne,
    );
    expect(
      find.bySemanticsLabel('Line 1: [[Plan|p]] becomes [[Roadmap|p]]'),
      findsOne,
    );
    expect(find.text('d.md'), findsOne);
    expect(find.text('It is not UTF-8 text.'), findsOne);
    expect(disk.writeCount, 0);

    await tester.tap(find.text('Update links'));
    await tester.pumpAndSettle();
    expect(confirmed, isTrue);
  });
}
