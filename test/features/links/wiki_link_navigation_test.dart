import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../support/plumo_test_theme.dart';
import '../../support/vault_fakes.dart';

Uint8List _text(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  late FakeVaultStorage disk;

  /// Opens `Home.md` in Reading, as a screen that can be left with Back.
  Future<void> openHome(WidgetTester tester) async {
    disk = FakeVaultStorage();
    disk.folders.addAll(<VaultPath>[
      VaultPath.parse('A'),
      VaultPath.parse('B'),
      VaultPath.parse('.hidden'),
    ]);
    disk.files.addAll(<VaultPath, Uint8List>{
      VaultPath.parse('Home.md'): _text(
        '# Home\n\n'
        'Go to [[other|the other note]].\n\n'
        'Pick [[Plan]].\n\n'
        'Write [[Missing]].\n\n'
        'Never [[../Escape]].\n\n'
        'Hidden [[Secret]].\n\n'
        'Here [[#Home]].\n',
      ),
      VaultPath.parse('Other.md'): _text('# Other\n\nBack to [[Home]].\n'),
      VaultPath.parse('A/Plan.md'): _text('# A plan\n'),
      VaultPath.parse('B/Plan.md'): _text('# B plan\n'),
      VaultPath.parse('.hidden/Secret.md'): _text('# Secret\n'),
    });
    final NoteService notes = NoteService(SerializedVaultStorage(disk));
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => NoteEditorPage(
                    notes: notes,
                    path: VaultPath.parse('Home.md'),
                    initialMode: EditorMode.reading,
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// The note of the screen on top.
  String onTop(WidgetTester tester) => tester
      .widget<NoteEditorPage>(find.byType(NoteEditorPage))
      .path
      .toString();

  testWidgets('a resolved link opens its note; Back returns', (tester) async {
    await openHome(tester);
    expect(onTop(tester), 'Home.md');

    await tester.tapOnText(find.textRange.ofSubstring('the other note'));
    await tester.pumpAndSettle();
    expect(onTop(tester), 'Other.md');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(onTop(tester), 'Home.md');
  });

  testWidgets('an ambiguous link never opens one of its notes', (tester) async {
    await openHome(tester);

    await tester.tapOnText(find.textRange.ofSubstring('Plan'));
    await tester.pumpAndSettle();

    expect(onTop(tester), 'Home.md');
    expect(
      find.text('Several notes are called "Plan": A/Plan.md, B/Plan.md.'),
      findsOne,
    );
  });

  testWidgets('missing, hidden, and invalid targets explain themselves', (
    tester,
  ) async {
    await openHome(tester);

    await tester.tapOnText(find.textRange.ofSubstring('Missing'));
    await tester.pumpAndSettle();
    expect(find.text('There is no note called "Missing" yet.'), findsOne);

    await tester.tapOnText(find.textRange.ofSubstring('Secret'));
    await tester.pumpAndSettle();
    expect(find.text('There is no note called "Secret" yet.'), findsOne);

    await tester.tapOnText(find.textRange.ofSubstring('../Escape'));
    await tester.pumpAndSettle();
    expect(
      find.text('A link path cannot have empty, "." or ".." parts.'),
      findsOne,
    );
    expect(onTop(tester), 'Home.md');
  });

  testWidgets('a link to the note itself stays on it', (tester) async {
    await openHome(tester);

    await tester.tapOnText(find.textRange.ofSubstring('#Home'));
    await tester.pumpAndSettle();

    expect(onTop(tester), 'Home.md');
    expect(find.byType(NoteEditorPage), findsOne);
  });

  testWidgets('following a link never changes a file', (tester) async {
    await openHome(tester);
    final Map<VaultPath, Uint8List> before = <VaultPath, Uint8List>{
      for (final MapEntry<VaultPath, Uint8List> e in disk.files.entries)
        e.key: Uint8List.fromList(e.value),
    };

    await tester.tapOnText(find.textRange.ofSubstring('the other note'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tapOnText(find.textRange.ofSubstring('Plan'));
    await tester.pump(const Duration(seconds: 2));

    expect(disk.files.keys.toSet(), before.keys.toSet());
    for (final VaultPath p in before.keys) {
      expect(disk.files[p], before[p], reason: '$p');
    }
  });
}
