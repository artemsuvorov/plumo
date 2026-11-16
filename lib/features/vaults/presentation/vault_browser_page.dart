import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../notes/application/note_service.dart';
import '../../notes/presentation/note_editor_page.dart';
import '../domain/vault_path.dart';
import '../../notes/domain/entry_name.dart';
import '../domain/vault_storage.dart';
import 'folder_picker_dialog.dart';
import 'name_dialog.dart';
import 'vault_browser_view_model.dart';
import 'vault_list_view_model.dart';

/// One vault folder: its subfolders and Markdown notes, creating, renaming,
/// moving, and deleting them, and opening a note in the editor.
class VaultBrowserPage extends StatefulWidget {
  const VaultBrowserPage({
    super.key,
    required this.title,
    required this.notes,
    required this.directory,
  });

  final String title;
  final NoteService notes;
  final VaultPath directory;

  @override
  State<VaultBrowserPage> createState() => _VaultBrowserPageState();
}

class _VaultBrowserPageState extends State<VaultBrowserPage> {
  late final VaultBrowserViewModel _viewModel = VaultBrowserViewModel(
    widget.notes,
    widget.directory,
  );

  @override
  void initState() {
    super.initState();
    _viewModel.load();
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _openFolder(VaultEntry folder) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => VaultBrowserPage(
          title: folder.path.name,
          notes: widget.notes,
          directory: folder.path,
        ),
      ),
    );
    // Entries may have changed while the subfolder was shown.
    await _viewModel.load();
  }

  Future<void> _openNote(VaultPath note) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            NoteEditorPage(notes: widget.notes, path: note),
      ),
    );
    await _viewModel.load();
  }

  Future<void> _createNote() async {
    final String? title = await showNameDialog(
      context,
      title: 'New note',
      confirmLabel: 'Create',
    );
    if (title == null) {
      return;
    }
    final VaultActionResult<VaultPath> created = await _viewModel.createNote(
      title,
    );
    _report(created);
    if (created is VaultActionDone<VaultPath> && mounted) {
      await _openNote(created.value);
    }
  }

  Future<void> _createFolder() async {
    final String? name = await showNameDialog(
      context,
      title: 'New folder',
      confirmLabel: 'Create',
    );
    if (name == null) {
      return;
    }
    _report(await _viewModel.createFolder(name));
  }

  Future<void> _rename(VaultEntry entry) async {
    final String? name = await showNameDialog(
      context,
      title: 'Rename "${_label(entry)}"',
      confirmLabel: 'Rename',
      initialValue: _label(entry),
    );
    if (name == null) {
      return;
    }
    _report(await _viewModel.rename(entry, name));
  }

  Future<void> _move(VaultEntry entry) async {
    final VaultPath? destination = await showFolderPicker(
      context,
      title: 'Move "${_label(entry)}" to',
      start: widget.directory,
      listSubfolders: _viewModel.subfolders,
      exclude: entry.isDirectory ? entry.path : null,
    );
    if (destination == null) {
      return;
    }
    _report(await _viewModel.move(entry, destination));
  }

  Future<void> _delete(VaultEntry entry) async {
    final VaultActionResult<DeletionImpact> impact = await _viewModel
        .deletionImpact(entry);
    if (!mounted) {
      return;
    }
    if (impact is! VaultActionDone<DeletionImpact>) {
      _report(impact);
      await _viewModel.load();
      return;
    }
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text('Delete "${_label(entry)}"?'),
        content: Text(_deletionWarning(impact.value)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    _report(await _viewModel.delete(entry));
  }

  static String _deletionWarning(DeletionImpact impact) {
    final int items = impact.containedItems;
    final int unsaved = impact.unsavedOpenNotes;
    return <String>[
      if (!impact.isFolder)
        'This note will be permanently deleted.'
      else if (items == 0)
        'This empty folder will be permanently deleted.'
      else
        'This folder and everything in it ($items '
            '${items == 1 ? 'item' : 'items'}, including files Plumo does '
            'not show) will be permanently deleted.',
      if (unsaved == 1)
        'It includes an open note with unsaved changes, which will be lost.'
      else if (unsaved > 1)
        'It includes $unsaved open notes with unsaved changes, which will '
            'be lost.',
      'This cannot be undone.',
    ].join(' ');
  }

  /// A note is shown to the user by its title, a folder by its name.
  static String _label(VaultEntry entry) =>
      entry.isDirectory ? entry.path.name : noteTitleOf(entry.path);

  void _report(VaultActionResult<Object?> result) {
    if (result is VaultActionFailed<Object?> && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(result.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _viewModel,
      builder: (BuildContext context, Widget? _) {
        final VaultBrowserState state = _viewModel.state;
        final bool loaded = state is VaultBrowserLoaded;
        return Scaffold(
          appBar: AppBar(
            title: Text(widget.title),
            actions: <Widget>[
              if (loaded)
                IconButton(
                  tooltip: 'New folder',
                  onPressed: _createFolder,
                  icon: const Icon(PlumoIcons.newFolder),
                ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: _viewModel.load,
                icon: const Icon(PlumoIcons.refresh),
              ),
            ],
          ),
          body: switch (state) {
            VaultBrowserLoading() => const Center(
              child: CircularProgressIndicator(),
            ),
            VaultBrowserFailed(:final String message) => Center(
              child: Padding(
                padding: const EdgeInsets.all(Space.xl),
                child: Text(message, textAlign: TextAlign.center),
              ),
            ),
            VaultBrowserLoaded(:final List<VaultEntry> entries)
                when entries.isEmpty =>
              _EmptyFolder(onCreateNote: _createNote),
            VaultBrowserLoaded(:final List<VaultEntry> entries) =>
              ListView.builder(
                padding: EdgeInsets.only(
                  top: Space.xs,
                  bottom: floatingActionsClearance(context),
                ),
                itemCount: entries.length,
                itemBuilder: (BuildContext context, int index) {
                  final VaultEntry entry = entries[index];
                  return ListTile(
                    leading: Icon(
                      entry.isDirectory ? PlumoIcons.folder : PlumoIcons.note,
                    ),
                    title: Text(entry.path.name),
                    onTap: () => entry.isDirectory
                        ? _openFolder(entry)
                        : _openNote(entry.path),
                    trailing: PopupMenuButton<void>(
                      tooltip: 'Actions for ${entry.path.name}',
                      icon: const Icon(PlumoIcons.more),
                      itemBuilder: (BuildContext context) =>
                          <PopupMenuEntry<void>>[
                            PopupMenuItem<void>(
                              onTap: () => _rename(entry),
                              child: const Text('Rename'),
                            ),
                            PopupMenuItem<void>(
                              onTap: () => _move(entry),
                              child: const Text('Move'),
                            ),
                            PopupMenuItem<void>(
                              onTap: () => _delete(entry),
                              child: const Text('Delete'),
                            ),
                          ],
                    ),
                  );
                },
              ),
          },
          floatingActionButton: loaded
              ? FloatingActionButton.extended(
                  onPressed: _createNote,
                  icon: const Icon(PlumoIcons.add),
                  label: const Text('New note'),
                )
              : null,
        );
      },
    );
  }
}

class _EmptyFolder extends StatelessWidget {
  const _EmptyFolder({required this.onCreateNote});

  final VoidCallback onCreateNote;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Text('No notes or folders here yet'),
            const SizedBox(height: Space.m),
            FilledButton(
              onPressed: onCreateNote,
              child: const Text('Create your first note'),
            ),
          ],
        ),
      ),
    );
  }
}
