import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/core/directory_sync.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/index/data/vault_indexes.dart';
import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/data/isolate_vault_scanner.dart';
import 'package:plumo/features/markdown/domain/link_target.dart';
import 'package:plumo/features/markdown/presentation/markdown_editing_controller.dart';
import 'package:plumo/features/notes/domain/entry_name.dart';
import 'package:plumo/features/notes/presentation/note_pane.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/data/local_vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/workspace/data/json_workspace_layout_store.dart';
import 'package:plumo/features/workspace/presentation/folder_tree_view.dart';

/// Drives the whole app over real storage through its UI, in the steps a
/// person takes. The end-to-end tests describe what to do; this knows how
/// it is done on screen, so a change of layout touches only this file.
class AppDriver {
  AppDriver(this.tester, {required this.documents, required this.support});

  final WidgetTester tester;
  final Directory documents;
  final Directory support;

  /// Windows has the workspace (sidebar tree, note beside it); Android has
  /// separate screens with Back between them.
  final bool workspace = Platform.isWindows;

  /// Where a vault's notes and folders are listed.
  Finder get _listing =>
      workspace ? find.byType(FolderTreeView) : find.byType(Scaffold).last;

  /// The entry [fileName] of the folder shown: by file name in the browser,
  /// by title (notes) in the workspace tree.
  Finder entry(String fileName) {
    final String shown = workspace && fileName.endsWith(noteExtension)
        ? noteTitleOf(VaultPath.parse(fileName))
        : fileName;
    return find.descendant(of: _listing, matching: find.text(shown));
  }

  /// What an empty folder (or vault) says.
  Finder emptyFolder() => find.text(
    workspace ? 'This vault is empty.' : 'No notes or folders here yet',
  );

  /// Temporary app directories. Android: the app-private locations real
  /// vaults use (ADR-007). Desktop: temp folders, so the user's Documents
  /// are not touched.
  static Future<(Directory, Directory)> createDirectories(String tag) async {
    final Directory documents =
        await (Platform.isAndroid
                ? await getApplicationDocumentsDirectory()
                : Directory.systemTemp)
            .createTemp('plumo_${tag}_docs_');
    final Directory support =
        await (Platform.isAndroid
                ? await getApplicationSupportDirectory()
                : Directory.systemTemp)
            .createTemp('plumo_${tag}_support_');
    return (documents, support);
  }

  /// Deletes the temporary directories. The app may still be writing its
  /// layout as a test ends (it saves on changes and when it goes away), so
  /// a folder in use is retried for a moment.
  static Future<void> deleteDirectories(
    Directory documents,
    Directory support,
  ) async {
    // An open index holds its database file.
    await _indexes?.closeAll();
    _indexes = null;
    for (final Directory dir in <Directory>[documents, support]) {
      for (int attempt = 0; ; attempt++) {
        try {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
          break;
        } on FileSystemException {
          if (attempt >= 10) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }
  }

  /// Starts the app, or starts it again over the same directories: a new
  /// app widget with new services. A real process restart is part of the
  /// manual checklist.
  Future<void> start({ExternalLinkOpener? openExternalLink}) async {
    // A restarted app starts its indexes again; the old ones stop, as they
    // would with the process.
    await _indexes?.closeAll();
    final VaultIndexes indexes = _indexes = VaultIndexes(
      Directory(p.join(support.path, 'indexes')),
    );
    final FileLinkUpdateJournals journals = linkJournals;
    await tester.pumpWidget(
      PlumoApp(
        key: UniqueKey(),
        vaultService: VaultService(
          registry: JsonVaultRegistry(
            File(p.join(support.path, 'vault_registry.json')),
          ),
          locations: LocalVaultLocations(p.join(documents.path, 'Plumo')),
          removalBlocker: (VaultId vault) async =>
              journals.removalBlockReason(vault.value),
        ),
        linkJournals: journals,
        linkScanner: IsolateVaultScanner.new,
        linkOffers: FileLinkOfferStore(
          Directory(p.join(support.path, 'link_offers')),
          syncDirectory: platformDirectorySync(),
        ),
        openExternalLink: openExternalLink,
        layoutStore: JsonWorkspaceLayoutStore(
          Directory(p.join(support.path, 'workspace')),
        ),
        openCatalog: (Vault vault, String rootPath, storage) =>
            indexes.open(vault.id, rootPath, storage),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Where the app keeps link-update journals, as `main.dart` has it.
  FileLinkUpdateJournals get linkJournals => FileLinkUpdateJournals(
    Directory(p.join(support.path, 'link_updates')),
    syncDirectory: platformDirectorySync(),
  );

  /// The indexes of the app [start] last started, as `main.dart` has them.
  static VaultIndexes? _indexes;
  VaultIndexes get indexes => _indexes!;

  File noteFile(String relativePath) => File(
    p.joinAll(<String>[documents.path, 'Plumo', ...relativePath.split('/')]),
  );

  /// Pumps until [condition] holds, such as a file a move puts in place.
  Future<void> pumpUntilTrue(bool Function() condition, String what) async {
    for (int i = 0; i < 100 && !condition(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (!condition()) {
      _report('Never true: $what');
    }
    expect(condition(), isTrue, reason: what);
  }

  /// Pumps until [finder] matches; real file I/O and the autosave delay
  /// take real time here.
  Future<void> pumpUntilFound(Finder finder) async {
    for (int i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (finder.evaluate().isEmpty) {
      _report('Not found: $finder');
    }
    expect(finder, findsWidgets);
  }

  Future<void> pumpUntilGone(Finder finder) async {
    for (int i = 0; i < 100 && finder.evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (finder.evaluate().isNotEmpty) {
      _report('Still there: $finder');
    }
    expect(finder, findsNothing);
  }

  /// What the screen held when a wait gave up, so an intermittent failure
  /// can be explained from its log alone.
  void _report(String problem) {
    final StringBuffer out = StringBuffer()..writeln('UI STATE ($problem)');
    final FocusNode? focus = FocusManager.instance.primaryFocus;
    out.writeln('  focus: $focus');
    final List<String> chain = <String>[];
    focus?.context?.visitAncestorElements((Element e) {
      chain.add(e.widget.runtimeType.toString());
      return chain.length < 12;
    });
    out
      ..writeln('  focus inside: ${chain.join(' < ')}')
      ..writeln('  name fields: ${_count(find.byType(InlineNameField))}')
      ..writeln('  menus: ${_count(find.byType(PopupMenuItem<int>))}')
      ..writeln('  dialogs: ${_count(find.byType(AlertDialog))}')
      ..writeln('  note panes: ${_count(find.byType(NotePane))}')
      ..writeln('  listing: ${_texts(_listing).take(20).join(' | ')}');
    // ignore: avoid_print
    print(out);
  }

  static int _count(Finder finder) => finder.evaluate().length;

  Iterable<String> _texts(Finder within) => <String>[
    for (final Element e
        in find.descendant(of: within, matching: find.byType(Text)).evaluate())
      (e.widget as Text).data ?? '',
  ].where((String t) => t.isNotEmpty);

  Future<void> tapWhenShown(Finder finder) async {
    await pumpUntilFound(finder);
    // A page that appears after real I/O is still animating in, and
    // ignores taps until it has settled.
    await tester.pumpAndSettle();
    await tester.tap(finder.first);
    await tester.pumpAndSettle();
  }

  /// Types [name] into the inline name field that is open and presses
  /// Enter.
  Future<void> typeName(String name) async {
    final Finder field = find.descendant(
      of: find.byType(InlineNameField),
      matching: find.byType(EditableText),
    );
    await pumpUntilFound(field);
    await tester.enterText(field, name);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    // The name is committed by real file I/O; until then the field still
    // shows it, and a tap on that text would land in the field.
    await pumpUntilGone(find.byType(InlineNameField));
  }

  /// The text field of the open note.
  Finder editorField() => find.descendant(
    of: find.byType(NotePane),
    matching: find.byWidgetPredicate(
      (Widget w) => w is TextField && w.controller is MarkdownEditingController,
    ),
  );

  String editorText() =>
      tester.widget<TextField>(editorField()).controller!.text;

  /// Creates a vault named [name] and opens it.
  Future<void> createVault(String name) async {
    if (workspace) {
      if (find.text('Create a vault').evaluate().isNotEmpty) {
        await tapWhenShown(find.text('Create a vault'));
      } else {
        await tapWhenShown(find.byTooltip('Switch vault'));
        await tapWhenShown(find.text('New vault'));
      }
      await typeName(name);
      await pumpUntilFound(find.byType(FolderTreeView));
      return;
    }
    await tapWhenShown(find.byTooltip('New vault'));
    await typeName(name);
    await tapWhenShown(find.text(name));
    // Opened once its screen shows: by then the vault is recorded as the
    // one used last, so a restart comes back to it.
    await pumpUntilFound(find.byTooltip('New note'));
  }

  /// Creates a note in the folder shown, gives it [title], and leaves it
  /// open in the editor.
  Future<void> createNote(String title) async {
    await tapWhenShown(
      workspace
          ? find.byTooltip(RegExp('^New note in '))
          : find.byTooltip('New note'),
    );
    await pumpUntilFound(editorField());
    await tapWhenShown(find.byTooltip('Rename note'));
    await typeName(title);
    await pumpUntilFound(find.text(title));
    await tester.pumpAndSettle();
  }

  /// Creates a folder in the folder shown and names it [name].
  Future<void> createFolder(String name) async {
    await tapWhenShown(
      workspace
          ? find.byTooltip(RegExp('^New folder in '))
          : find.byTooltip('New folder'),
    );
    await typeName(name);
    await pumpUntilFound(find.text(name));
  }

  /// Opens the note listed as [fileName] in the folder shown.
  Future<void> openNote(String fileName) async {
    await tapWhenShown(entry(fileName));
    await pumpUntilFound(editorField());
  }

  /// Leaves the open note and waits until its document is closed, so that
  /// a file written next is not mistaken for a change to an open note.
  /// The workspace closes the note's tab; a screen is left with Back.
  Future<void> leaveNote(String fileName) async {
    if (workspace) {
      // The note's tab has the close button.
      await tapWhenShown(
        find.byTooltip('Close ${noteTitleOf(VaultPath.parse(fileName))}'),
      );
      await pumpUntilGone(find.byType(NotePane));
    } else {
      await tester.pageBack();
      await tester.pumpAndSettle();
      await pumpUntilGone(find.byType(NotePane));
    }
    await pumpUntilFound(entry(fileName));
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Picks [action] from the menu of the entry listed as [name].
  Future<void> chooseAction(String name, String action) async {
    await tapWhenShown(find.byTooltip('Actions for $name'));
    await tapWhenShown(find.text(action));
  }

  Future<void> renameEntry(String name, String newName) async {
    await chooseAction(name, 'Rename');
    await typeName(newName);
  }
}
