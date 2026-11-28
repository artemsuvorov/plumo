import 'package:material_ui/material_ui.dart';

import '../../links/application/link_updater.dart';
import '../../links/presentation/link_update_views.dart';
import '../../sync/presentation/sync_panel.dart';
import '../../../design/design.dart';
import '../../notes/application/note_service.dart';
import '../../notes/presentation/note_editor_page.dart';
import '../../index/application/vault_index.dart';
import '../../search/presentation/search_page.dart';
import '../domain/vault.dart';
import '../domain/vault_path.dart';
import '../../notes/domain/entry_name.dart';
import '../domain/vault_storage.dart';
import 'deletion_dialog.dart';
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
    this.vault,
  });

  final String title;
  final NoteService notes;
  final VaultPath directory;

  /// Offered by tapping the title at the vault root, to choose another
  /// vault.
  final VoidCallback? onSwitchVault;

  /// The vault shown, for its sync status at the root; null in tests that
  /// do not need it.
  final VaultId? vault;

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
          vault: widget.vault,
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

  /// Opens the search screen over the whole vault.
  Future<void> _search() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => SearchPage(
          index: switch (widget.notes.catalog) {
            final VaultIndex index => index,
            _ => null,
          },
          onOpen: _openNote,
        ),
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
    final bool confirmed = await confirmDeletion(
      context,
      label: _label(entry),
      impact: impact.value,
    );
    if (!confirmed) {
      return;
    }
    _report(await _viewModel.delete(entry));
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

  /// The same actions behind the "more" button and a long press.
  List<ContextMenuEntry> _actionsFor(VaultEntry entry) => <ContextMenuEntry>[
    ContextMenuAction(
      label: 'Rename',
      icon: PlumoIcons.rename,
      onSelected: () => _rename(entry),
    ),
    ContextMenuAction(
      label: 'Move',
      icon: PlumoIcons.move,
      onSelected: () => _move(entry),
    ),
    const ContextMenuDivider(),
    ContextMenuAction(
      label: 'Delete',
      icon: PlumoIcons.delete,
      destructive: true,
      onSelected: () => _delete(entry),
    ),
  ];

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
              IconButton(
                tooltip: 'Search notes',
                onPressed: _search,
                icon: const Icon(PlumoIcons.search),
              ),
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
          body: Column(
            children: <Widget>[
              // Sync status and actions of a bound vault, at its root.
              if (widget.directory.isRoot)
                if (widget.vault case final VaultId vault)
                  SyncPanel(vault: vault),
              // Link updates waiting for a decision (ADR-013), at the top
              // of the vault.
              if (widget.directory.isRoot)
                if (widget.notes.linkUpdates case final LinkUpdater updates)
                  LinkUpdateNotice(updater: updates),
              // Links a rename or move broke (ADR-011, section 8), in
              // every folder, where renames and moves are made.
              if (widget.notes.linkUpdates != null)
                LinkUpdateOfferBar(notes: widget.notes),
              Expanded(
                child: switch (state) {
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
                    const _EmptyFolder(),
                  VaultBrowserLoaded(:final List<VaultEntry> entries) =>
                    ListView.builder(
                      // Room under the last row for the floating button.
                      padding: const EdgeInsets.only(
                        top: Space.xs,
                        bottom: floatingActionClearance,
                      ),
                      itemCount: entries.length,
                      itemBuilder: (BuildContext context, int index) {
                        final VaultEntry entry = entries[index];
                        return ListTile(
                          leading: Icon(
                            entry.isDirectory
                                ? PlumoIcons.folder
                                : PlumoIcons.note,
                          ),
                          title: entry.path == _renaming
                              ? InlineNameField(
                                  initialValue: _label(entry),
                                  semanticLabel:
                                      'New name for ${_label(entry)}',
                                  onSubmit: (String name) =>
                                      _applyName(entry, name),
                                  onDone: () =>
                                      setState(() => _renaming = null),
                                )
                              : Text(entry.path.name),
                          onTap: entry.path == _renaming
                              ? null
                              : () => entry.isDirectory
                                    ? _openFolder(entry)
                                    : _openNote(entry.path),
                          onLongPress: entry.path == _renaming
                              ? null
                              : () => openContextMenu(
                                  context,
                                  position: Offset.zero,
                                  entries: _actionsFor(entry),
                                  title: entry.path.name,
                                ),
                          trailing: ContextMenuButton(
                            tooltip: 'Actions for ${entry.path.name}',
                            title: entry.path.name,
                            entries: () => _actionsFor(entry),
                          ),
                        );
                      },
                    ),
                },
              ),
            ],
          ),
          // One primary action, floating; New folder is contextual, in
          // the app bar, and acts on the folder shown.
          floatingActionButton: loaded
              ? FloatingActionButton(
                  // No hero: the vault list's and the browser's buttons
                  // would otherwise fly between the pages, and a tap during
                  // the flight does nothing.
                  heroTag: null,
                  tooltip: 'New note',
                  onPressed: _createNote,
                  child: const Icon(PlumoIcons.newNote),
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
  const _EmptyFolder();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Text('No notes or folders here yet'),
            const SizedBox(height: Space.xs),
            Text(
              'Use the New note button to start one.',
              textAlign: TextAlign.center,
              style: TextStyle(color: PlumoColors.of(context).textMuted),
            ),
          ],
        ),
      ),
    );
  }
}
