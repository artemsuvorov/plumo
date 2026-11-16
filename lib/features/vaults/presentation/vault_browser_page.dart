import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../notes/application/note_service.dart';
import '../../notes/presentation/note_editor_page.dart';
import '../domain/vault_path.dart';
import '../../notes/domain/entry_name.dart';
import '../domain/vault_storage.dart';
import 'folder_picker_dialog.dart';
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
    this.onSwitchVault,
  });

  final String title;
  final NoteService notes;
  final VaultPath directory;

  /// Offered by tapping the title at the vault root, to choose another
  /// vault.
  final VoidCallback? onSwitchVault;

  @override
  State<VaultBrowserPage> createState() => _VaultBrowserPageState();
}

class _VaultBrowserPageState extends State<VaultBrowserPage> {
  late final VaultBrowserViewModel _viewModel = VaultBrowserViewModel(
    widget.notes,
    widget.directory,
  );

  /// The entry whose name is being edited in place, if any.
  VaultPath? _renaming;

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

  /// Creates an Untitled note and opens it; it is named later, in place.
  Future<void> _createNote() async {
    final VaultActionResult<VaultPath> created = await _viewModel.createNote();
    _report(created);
    if (created is VaultActionDone<VaultPath> && mounted) {
      await _openNote(created.value);
    }
  }

  /// Creates a New folder and lets the user name it in its row.
  Future<void> _createFolder() async {
    final VaultActionResult<VaultPath> created = await _viewModel
        .createFolder();
    _report(created);
    if (created is VaultActionDone<VaultPath> && mounted) {
      setState(() => _renaming = created.value);
    }
  }

  void _rename(VaultEntry entry) => setState(() => _renaming = entry.path);

  Future<String?> _applyName(VaultEntry entry, String name) async {
    final VaultActionResult<VaultPath> renamed = await _viewModel.rename(
      entry,
      name,
    );
    return switch (renamed) {
      VaultActionFailed<VaultPath>(:final String message) => message,
      VaultActionDone<VaultPath>() => null,
    };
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
            title: _title(),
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
                padding: const EdgeInsets.symmetric(vertical: Space.xs),
                itemCount: entries.length,
                itemBuilder: (BuildContext context, int index) {
                  final VaultEntry entry = entries[index];
                  return ListTile(
                    leading: Icon(
                      entry.isDirectory ? PlumoIcons.folder : PlumoIcons.note,
                    ),
                    title: entry.path == _renaming
                        ? InlineNameField(
                            initialValue: _label(entry),
                            semanticLabel: 'New name for ${_label(entry)}',
                            onSubmit: (String name) => _applyName(entry, name),
                            onDone: () => setState(() => _renaming = null),
                          )
                        : Text(entry.path.name),
                    onTap: entry.path == _renaming
                        ? null
                        : () => entry.isDirectory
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
          bottomNavigationBar: loaded
              ? BottomActionBar(
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: _createNote,
                      icon: const Icon(PlumoIcons.add),
                      label: const Text('New note'),
                    ),
                  ],
                )
              : null,
        );
      },
    );
  }

  /// The folder name; at the vault root, a button to switch vaults.
  Widget _title() {
    final VoidCallback? switchVault = widget.onSwitchVault;
    if (switchVault == null || !widget.directory.isRoot) {
      return Text(widget.title);
    }
    return Tooltip(
      message: 'Switch vault',
      child: InkWell(
        onTap: switchVault,
        borderRadius: Radii.controlRadius,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.xs),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Flexible(
                child: Text(widget.title, overflow: TextOverflow.ellipsis),
              ),
              const SizedBox(width: Space.xs),
              const Icon(PlumoIcons.expand),
            ],
          ),
        ),
      ),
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
