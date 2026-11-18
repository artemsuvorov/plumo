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

/// Many short paragraphs, so that what follows is off screen.
String _filler(int n) =>
    List<String>.generate(n, (int i) => 'Filler paragraph $i.').join('\n\n');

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
        'Reserved [[CON]].\n\n'
        'Far: [[Other#Far|far away]] and [[Other#Nowhere|nowhere]].\n\n'
        'Down [[#Bottom|to the bottom]].\n\n'
        '${_filler(60)}\n\n'
        '## Bottom\n\nAfter the heading.\n\n${_filler(20)}\n',
      ),
      VaultPath.parse('Other.md'): _text(
        '# Other\n\n${_filler(60)}\n\n## Far\n\nArrived.\n',
      ),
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

  /// The span that draws [text] in the Reading view.
  TextSpan spanOf(WidgetTester tester, String text) {
    for (final RichText rich in tester.widgetList<RichText>(
      find.byType(RichText),
    )) {
      TextSpan? found;
      rich.text.visitChildren((InlineSpan span) {
        if (span is TextSpan && span.text == text) {
          found = span;
          return false;
        }
        return true;
      });
      if (found != null) {
        return found!;
      }
    }
    throw StateError('No span "$text"');
  }

  Future<void> follow(WidgetTester tester, String text) async {
    await tester.tapOnText(find.textRange.ofSubstring(text));
    await tester.pumpAndSettle();
  }

  testWidgets('a resolved link opens its note; Back returns', (tester) async {
    await openHome(tester);
    expect(onTop(tester), 'Home.md');

    await follow(tester, 'the other note');
    expect(onTop(tester), 'Other.md');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(onTop(tester), 'Home.md');
  });

  testWidgets('links look resolved, ambiguous, or unresolved', (tester) async {
    await openHome(tester);

    expect(
      spanOf(tester, 'the other note').style!.decorationStyle,
      TextDecorationStyle.solid,
    );
    final TextSpan plan = spanOf(tester, 'Plan');
    expect(plan.style!.decorationStyle, TextDecorationStyle.dotted);
    expect(plan.semanticsLabel, 'Plan (several notes)');
    final TextSpan missing = spanOf(tester, 'Missing');
    expect(missing.style!.decorationStyle, TextDecorationStyle.dashed);
    expect(missing.semanticsLabel, 'Missing (no note yet)');
    expect(
      spanOf(tester, '../Escape').style!.decorationStyle,
      TextDecorationStyle.dashed,
    );
  });

  testWidgets('an ambiguous link lets the user choose; never picks itself', (
    tester,
  ) async {
    await openHome(tester);

    await follow(tester, 'Plan');
    expect(onTop(tester), 'Home.md', reason: 'nothing opened yet');
    expect(find.text('Several notes are called "Plan"'), findsOne);
    expect(find.text('A/Plan'), findsOne);

    await tester.tap(find.text('B/Plan'));
    await tester.pumpAndSettle();
    expect(onTop(tester), 'B/Plan.md');
  });

  testWidgets('an unresolved link creates its note only when asked', (
    tester,
  ) async {
    await openHome(tester);

    // Dismissed: nothing is created.
    await follow(tester, 'Missing');
    expect(find.text('Create note "Missing" in the vault'), findsOne);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(disk.files.containsKey(VaultPath.parse('Missing.md')), isFalse);

    await follow(tester, 'Missing');
    await tester.tap(find.text('Create note "Missing" in the vault'));
    await tester.pumpAndSettle();
    expect(disk.files[VaultPath.parse('Missing.md')], isEmpty);
    expect(onTop(tester), 'Missing.md');

    // Back on the linking note, the link now looks resolved, and the
    // linking note is unchanged.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      spanOf(tester, 'Missing').style!.decorationStyle,
      TextDecorationStyle.solid,
    );
    expect(
      utf8.decode(disk.files[VaultPath.parse('Home.md')]!),
      contains('Write [[Missing]].'),
    );
  });

  testWidgets('targets that cannot be notes explain themselves', (
    tester,
  ) async {
    await openHome(tester);

    await follow(tester, '../Escape');
    expect(
      find.text('A link path cannot have empty, "." or ".." parts.'),
      findsOne,
    );
    await follow(tester, 'CON');
    expect(find.textContaining('There is no note called "CON".'), findsOne);
    expect(onTop(tester), 'Home.md');
  });

  testWidgets('a heading link opens the note at the heading, no keyboard', (
    tester,
  ) async {
    await openHome(tester);

    await follow(tester, 'far away');
    await tester.pumpAndSettle();

    expect(onTop(tester), 'Other.md');
    final TextField field = tester.widget<TextField>(find.byType(TextField));
    final String text = field.controller!.text;
    expect(field.controller!.selection.baseOffset, text.indexOf('## Far'));
    expect(field.scrollController!.offset, greaterThan(0));
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('a missing heading opens the note at the top and says so', (
    tester,
  ) async {
    await openHome(tester);

    await follow(tester, 'nowhere');
    await tester.pumpAndSettle();

    expect(onTop(tester), 'Other.md');
    expect(find.text('There is no heading "Nowhere" in "Other".'), findsOne);
  });

  testWidgets('a heading of the same note scrolls Reading to it', (
    tester,
  ) async {
    await openHome(tester);
    expect(find.text('Bottom'), findsNothing, reason: 'not built yet');

    await follow(tester, 'to the bottom');
    await tester.pumpAndSettle();

    expect(onTop(tester), 'Home.md');
    final Rect heading = tester.getRect(find.text('Bottom'));
    final Size screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(heading.top, inInclusiveRange(0, screen.height / 2));
  });

  testWidgets('following links never changes a file', (tester) async {
    await openHome(tester);
    final Map<VaultPath, Uint8List> before = <VaultPath, Uint8List>{
      for (final MapEntry<VaultPath, Uint8List> e in disk.files.entries)
        e.key: Uint8List.fromList(e.value),
    };

    await follow(tester, 'the other note');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await follow(tester, 'Plan');
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await follow(tester, 'to the bottom');
    await tester.pump(const Duration(seconds: 2));

    expect(disk.files.keys.toSet(), before.keys.toSet());
    for (final VaultPath p in before.keys) {
      expect(disk.files[p], before[p], reason: '$p');
    }
  });
}
