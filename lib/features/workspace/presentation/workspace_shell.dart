import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/layout_mode.dart';
import '../../../app/settings_page.dart';
import '../../../design/design.dart';
import '../../notes/application/note_service.dart';
import '../../notes/domain/entry_name.dart';
import '../../notes/presentation/note_pane.dart';
import '../../settings/application/settings_controller.dart';
import '../../vaults/application/vault_service.dart';
import '../../vaults/domain/vault.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/presentation/deletion_dialog.dart';
import '../../vaults/presentation/folder_picker_dialog.dart';
import '../../vaults/presentation/vault_list_page.dart';
import '../../vaults/presentation/vault_list_view_model.dart';
import 'folder_tree_controller.dart';
import 'folder_tree_view.dart';

/// Widths the sidebar may be resized to.
const double _minSidebar = 220;
const double _maxSidebar = 360;
const double _defaultSidebar = 260;

/// The Windows workspace: one persistent screen with the vault switcher
/// and folder tree in a sidebar and the selected note in the main area.
///
/// Switching notes or vaults goes through [NotePaneState.prepareToLeave],
/// so a note whose edits cannot be saved is never dropped without the
/// user's decision. On a narrow window the sidebar becomes an overlay.
class WorkspaceShell extends StatefulWidget {
  const WorkspaceShell({
    super.key,
    required this.vaults,
    required this.settings,
    this.pickDirectory,
  });

  final VaultListViewModel vaults;
  final SettingsController settings;
  final DirectoryPicker? pickDirectory;

  @override
  State<WorkspaceShell> createState() => _WorkspaceShellState();
}

class _WorkspaceShellState extends State<WorkspaceShell> {
  final GlobalKey<ScaffoldState> _scaffold = GlobalKey<ScaffoldState>();

  /// Holds keyboard focus when nothing inside does. When the main area
  /// changes, the control that had focus (often the editor) goes away;
  /// focus is taken back here so the shortcuts keep working.
  final FocusNode _shellFocus = FocusNode(debugLabel: 'workspace');
  GlobalKey<NotePaneState> _pane = GlobalKey<NotePaneState>();

  VaultSummary? _vault;
  NoteService? _notes;
  FolderTreeController? _tree;
  VaultPath? _openNote;
  VaultPath? _renaming;
  bool _showSettings = false;
  bool _creatingVault = false;
  bool _sidebarVisible = true;
  double _sidebarWidth = _defaultSidebar;
  bool _startPending = true;
  bool _narrow = false;

  VaultListViewModel get _vaults => widget.vaults;

  @override
  void initState() {
    super.initState();
    _vaults.addListener(_onVaults);
    _startIfLoaded();
  }

  @override
  void dispose() {
    _shellFocus.dispose();
    _vaults.removeListener(_onVaults);
    _tree?.dispose();
    super.dispose();
  }

  void _onVaults() {
    _startIfLoaded();
    if (mounted) {
      setState(() {});
    }
  }

  /// Once, when the vault list first arrives: open the vault used last.
  void _startIfLoaded() {
    final VaultListState state = _vaults.state;
    if (_startPending && state is! VaultListLoading) {
      _startPending = false;
      final VaultSummary? last = state is VaultListLoaded
          ? lastOpenedVault(state.vaults)
          : null;
      if (last != null) {
        unawaited(_openVault(last));
      }
    }
  }

  List<VaultSummary> get _summaries => switch (_vaults.state) {
    VaultListLoaded(:final List<VaultSummary> vaults) => vaults,
    _ => const <VaultSummary>[],
  };

  void _showMessage(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _report(VaultActionResult<Object?> result) {
    if (result case VaultActionFailed<Object?>(:final String message)) {
      _showMessage(message);
    }
  }

  /// Saves and lets go of the note shown. False when the user chose to
  /// stay with a note that could not be saved.
  Future<bool> _leaveNote() async {
    final NotePaneState? pane = _pane.currentState;
    return pane == null || await pane.prepareToLeave();
  }

  Future<void> _openVault(VaultSummary summary) async {
    if (!summary.available) {
      _showMessage(
        'The folder of "${summary.vault.name}" is missing or cannot be read: '
        '${summary.locationLabel}',
      );
      return;
    }
    if (!await _leaveNote()) {
      return;
    }
    final VaultActionResult<NoteService> opened = await _vaults.openVault(
      summary.vault.id,
    );
    if (!mounted) {
      return;
    }
    switch (opened) {
      case VaultActionFailed<NoteService>(:final String message):
        _showMessage(message);
      case VaultActionDone<NoteService>(:final NoteService value):
        final FolderTreeController tree = FolderTreeController(value);
        final FolderTreeController? old = _tree;
        setState(() {
          _vault = summary;
          _notes = value;
          _tree = tree;
          _openNote = null;
          _renaming = null;
          _showSettings = false;
        });
        old?.dispose();
        await tree.refresh();
        // The vault just used moves to the top of the switcher.
        await _vaults.load();
    }
  }

  Future<void> _openVaultWithId(VaultId id) async {
    await _vaults.load();
    for (final VaultSummary summary in _summaries) {
      if (summary.vault.id == id) {
        await _openVault(summary);
        return;
      }
    }
  }

  Future<String?> _createVault(String name) async {
    final VaultActionResult<Vault> created = await _vaults.createVault(name);
    switch (created) {
      case VaultActionFailed<Vault>(:final String message):
        return message;
      case VaultActionDone<Vault>(:final Vault value):
        unawaited(_openVaultWithId(value.id));
        return null;
    }
  }

  Future<void> _addFolder(DirectoryPicker picker) async {
    final String? path = await picker();
    if (path == null) {
      return;
    }
    final VaultActionResult<Vault> added = await _vaults.addExistingFolder(
      path,
    );
    _report(added);
    if (added case VaultActionDone<Vault>(:final Vault value)) {
      await _openVaultWithId(value.id);
    }
  }

  Future<void> _removeVault(VaultSummary summary) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text('Remove "${summary.vault.name}" from the list?'),
        content: const Text(
          'The folder and its notes are not deleted. You can add the folder '
          'again later.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !await _leaveNote()) {
      return;
    }
    final FolderTreeController? old = _tree;
    setState(() {
      _vault = null;
      _notes = null;
      _tree = null;
      _openNote = null;
    });
    old?.dispose();
    _report(await _vaults.removeVault(summary.vault.id));
  }

  Future<void> _showNote(VaultPath path) async {
    if (path == _openNote && !_showSettings) {
      return;
    }
    if (!await _leaveNote() || !mounted) {
      return;
    }
    setState(() {
      _pane = GlobalKey<NotePaneState>();
      _openNote = path;
      _showSettings = false;
    });
    unawaited(_tree?.select(path));
    if (_narrow) {
      _scaffold.currentState?.closeDrawer();
    }
  }

  /// Closes the note shown, once it is saved or the user let it go.
  Future<void> _closeNote() async {
    if (_openNote == null || _showSettings || !await _leaveNote()) {
      return;
    }
    if (mounted) {
      setState(() => _openNote = null);
      _shellFocus.requestFocus();
    }
  }

  Future<void> _newNote() async {
    final FolderTreeController? tree = _tree;
    if (tree == null) {
      return;
    }
    final VaultActionResult<VaultPath> created = await tree.createNote();
    _report(created);
    if (created case VaultActionDone<VaultPath>(:final VaultPath value)) {
      await _showNote(value);
    }
  }

  Future<void> _newFolder() async {
    final FolderTreeController? tree = _tree;
    if (tree == null) {
      return;
    }
    final VaultActionResult<VaultPath> created = await tree.createFolder();
    _report(created);
    if (created case VaultActionDone<VaultPath>(:final VaultPath value)) {
      setState(() => _renaming = value);
    }
  }

  Future<String?> _rename(VaultPath path, String name) async {
    final VaultActionResult<VaultPath> renamed = await _tree!.rename(
      path,
      name,
    );
    return switch (renamed) {
      VaultActionFailed<VaultPath>(:final String message) => message,
      VaultActionDone<VaultPath>() => null,
    };
  }

  Future<void> _onTreeAction(TreeRow row, TreeAction action) async {
    final FolderTreeController tree = _tree!;
    switch (action) {
      case TreeAction.newNote:
        await tree.select(row.path);
        await _newNote();
      case TreeAction.newFolder:
        await tree.select(row.path);
        await _newFolder();
      case TreeAction.rename:
        setState(() => _renaming = row.path);
      case TreeAction.move:
        await _move(row);
      case TreeAction.delete:
        await _delete(row);
    }
  }

  String _labelOf(TreeRow row) =>
      row.isFolder ? row.path.name : noteTitleOf(row.path);

  Future<void> _move(TreeRow row) async {
    final FolderTreeController tree = _tree!;
    final VaultPath? destination = await showFolderPicker(
      context,
      title: 'Move "${_labelOf(row)}" to',
      start: row.path.parent,
      listSubfolders: tree.subfolders,
      exclude: row.isFolder ? row.path : null,
    );
    if (destination != null) {
      _report(await tree.move(row.path, destination));
    }
  }

  Future<void> _delete(TreeRow row) async {
    final FolderTreeController tree = _tree!;
    final VaultActionResult<DeletionImpact> impact = await tree.deletionImpact(
      row.path,
    );
    if (!mounted) {
      return;
    }
    switch (impact) {
      case VaultActionFailed<DeletionImpact>():
        _report(impact);
        await tree.refresh();
      case VaultActionDone<DeletionImpact>(:final DeletionImpact value):
        if (await confirmDeletion(
          context,
          label: _labelOf(row),
          impact: value,
        )) {
          // An open note inside is ended by the deletion; its pane closes
          // through onGone.
          _report(await tree.delete(row.path));
        }
    }
  }

  void _renameSelected() {
    final VaultPath? selected = _openNote ?? _tree?.selected;
    if (selected != null && _tree != null) {
      setState(() => _renaming = selected);
    }
  }

  void _toggleSidebar() {
    if (_narrow) {
      final ScaffoldState? scaffold = _scaffold.currentState;
      if (scaffold == null) {
        return;
      }
      scaffold.isDrawerOpen ? scaffold.closeDrawer() : scaffold.openDrawer();
      return;
    }
    setState(() => _sidebarVisible = !_sidebarVisible);
  }

  void _closeSettings() {
    if (_showSettings) {
      setState(() => _showSettings = false);
    }
  }

  /// Settings replace the note in the main area, so the note is let go
  /// of first, like switching to another note.
  Future<void> _openSettings() async {
    if (_showSettings || !await _leaveNote() || !mounted) {
      return;
    }
    setState(() => _showSettings = true);
    _shellFocus.requestFocus();
    if (_narrow) {
      _scaffold.currentState?.closeDrawer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
            unawaited(_newNote()),
        const SingleActivator(
          LogicalKeyboardKey.keyN,
          control: true,
          shift: true,
        ): () =>
            unawaited(_newFolder()),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true):
            _toggleSidebar,
        const SingleActivator(LogicalKeyboardKey.f2): _renameSelected,
        // Escape leaves Settings, as it leaves inline fields and menus.
        const SingleActivator(LogicalKeyboardKey.escape): _closeSettings,
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () =>
            unawaited(_closeNote()),
      },
      // Holds focus when nothing inside does, so the shortcuts work from
      // the start.
      child: Focus(
        focusNode: _shellFocus,
        autofocus: true,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            _narrow =
                layoutModeForWidth(constraints.maxWidth) == LayoutMode.compact;
            final Widget main = _mainArea();
            if (_narrow) {
              return Scaffold(
                key: _scaffold,
                drawer: Drawer(
                  width: _sidebarWidth,
                  shape: const RoundedRectangleBorder(),
                  child: _sidebar(),
                ),
                body: SafeArea(child: main),
              );
            }
            return Scaffold(
              key: _scaffold,
              body: SafeArea(
                child: Row(
                  children: <Widget>[
                    if (_sidebarVisible) ...<Widget>[
                      SizedBox(width: _sidebarWidth, child: _sidebar()),
                      _ResizeHandle(
                        onResize: (double delta) => setState(
                          () => _sidebarWidth = (_sidebarWidth + delta).clamp(
                            _minSidebar,
                            _maxSidebar,
                          ),
                        ),
                      ),
                    ],
                    Expanded(child: main),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Shown in the header of the main area when the sidebar is hidden.
  Widget? _sidebarButton() => _narrow || !_sidebarVisible
      ? IconButton(
          tooltip: 'Show sidebar',
          icon: const Icon(PlumoIcons.sidebar),
          onPressed: _toggleSidebar,
        )
      : null;

  Widget _sidebar() {
    final PlumoColors colors = PlumoColors.of(context);
    final FolderTreeController? tree = _tree;
    return ColoredBox(
      color: colors.chrome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _VaultSwitcher(
            current: _vault,
            vaults: _summaries,
            canOpenFolder: widget.pickDirectory != null,
            onOpen: (VaultSummary v) => unawaited(_openVault(v)),
            onNewVault: () => setState(() => _creatingVault = true),
            onOpenFolder: () => unawaited(_addFolder(widget.pickDirectory!)),
            onRemove: (VaultSummary v) => unawaited(_removeVault(v)),
            onHideSidebar: _narrow ? null : _toggleSidebar,
          ),
          if (_creatingVault)
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.m, 0, Space.m, Space.s),
              child: InlineNameField(
                initialValue: '',
                hintText: 'Name of the new vault',
                semanticLabel: 'New vault name',
                onSubmit: _createVault,
                onDone: () => setState(() => _creatingVault = false),
              ),
            ),
          if (tree != null)
            _FilesBar(
              tree: tree,
              vaultName: _vault?.vault.name ?? '',
              onNewNote: () => unawaited(_newNote()),
              onNewFolder: () => unawaited(_newFolder()),
            ),
          Expanded(
            child: tree == null
                ? const SizedBox.shrink()
                : FolderTreeView(
                    tree: tree,
                    openNote: _showSettings ? null : _openNote,
                    renaming: _renaming,
                    onOpenNote: (VaultPath path) => unawaited(_showNote(path)),
                    onAction: (TreeRow row, TreeAction action) =>
                        unawaited(_onTreeAction(row, action)),
                    onRename: _rename,
                    onRenameDone: () => setState(() => _renaming = null),
                  ),
          ),
          // Same strip as the note's status bar beside it; the whole strip
          // is the Settings button.
          BarStrip(
            padded: false,
            child: Semantics(
              button: true,
              selected: _showSettings,
              // A transparent Material above the strip's tone, so hover and
              // press are drawn on top of it rather than underneath.
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: () => unawaited(_openSettings()),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: PlumoDensity.of(context).statusBarHeight,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.m),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            PlumoIcons.settings,
                            color: _showSettings ? colors.text : null,
                          ),
                          const SizedBox(width: Space.s),
                          Text(
                            'Settings',
                            style: _showSettings
                                ? TextStyle(color: colors.text)
                                : null,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mainArea() {
    final NoteService? notes = _notes;
    final VaultPath? note = _openNote;
    if (_showSettings) {
      return Material(
        color: PlumoColors.of(context).canvas,
        child: Column(
          children: <Widget>[
            AppBar(
              primary: false,
              automaticallyImplyLeading: false,
              leading: _sidebarButton(),
              title: const Text('Settings'),
              actions: <Widget>[
                IconButton(
                  tooltip: 'Close settings',
                  icon: const Icon(PlumoIcons.close),
                  onPressed: _closeSettings,
                ),
              ],
            ),
            Expanded(child: SettingsPage(settings: widget.settings)),
          ],
        ),
      );
    }
    if (notes != null && note != null) {
      return NotePane(
        key: _pane,
        notes: notes,
        path: note,
        leading: _sidebarButton(),
        onGone: () {
          setState(() => _openNote = null);
          _shellFocus.requestFocus();
        },
        onCloseRequested: () => unawaited(_closeNote()),
        onPathChanged: (VaultPath path) {
          setState(() => _openNote = path);
          unawaited(_tree?.refresh().then((_) => _tree?.select(path)));
        },
      );
    }
    return Material(
      color: PlumoColors.of(context).canvas,
      child: Column(
        children: <Widget>[
          AppBar(
            primary: false,
            automaticallyImplyLeading: false,
            leading: _sidebarButton(),
          ),
          Expanded(child: _emptyState()),
        ],
      ),
    );
  }

  Widget _emptyState() {
    final DirectoryPicker? picker = widget.pickDirectory;
    final Widget content = switch (_vaults.state) {
      VaultListLoading() => const CircularProgressIndicator(),
      VaultListFailed(:final String message) => Text(
        message,
        textAlign: TextAlign.center,
      ),
      // One primary action for notes: New note in the sidebar. The empty
      // state says how to reach it rather than repeating it.
      VaultListLoaded() when _notes != null => Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Text('No note is open'),
          const SizedBox(height: Space.xs),
          Text(
            'Choose a note in the sidebar, or press Ctrl+N for a new one.',
            textAlign: TextAlign.center,
            style: TextStyle(color: PlumoColors.of(context).textMuted),
          ),
        ],
      ),
      VaultListLoaded() => Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Text('Open a vault to start, or create one.'),
          const SizedBox(height: Space.m),
          Wrap(
            spacing: Space.s,
            runSpacing: Space.s,
            alignment: WrapAlignment.center,
            children: <Widget>[
              FilledButton.icon(
                onPressed: () => setState(() => _creatingVault = true),
                icon: const Icon(PlumoIcons.add),
                label: const Text('Create a vault'),
              ),
              if (picker != null)
                OutlinedButton.icon(
                  onPressed: () => unawaited(_addFolder(picker)),
                  icon: const Icon(PlumoIcons.folderOpen),
                  label: const Text('Open folder'),
                ),
            ],
          ),
        ],
      ),
    };
    return Center(
      child: Padding(padding: const EdgeInsets.all(Space.xl), child: content),
    );
  }
}

/// The row above the tree: where new notes and folders will go, and the
/// actions on the tree, as one group of equal icon buttons.
class _FilesBar extends StatelessWidget {
  const _FilesBar({
    required this.tree,
    required this.vaultName,
    required this.onNewNote,
    required this.onNewFolder,
  });

  final FolderTreeController tree;
  final String vaultName;
  final VoidCallback onNewNote;
  final VoidCallback onNewFolder;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: tree,
      builder: (BuildContext context, Widget? _) {
        // The tree's highlight shows the selection; the tooltips say where
        // that puts a new note or folder.
        final VaultPath target = tree.targetFolder;
        final String place = target.isRoot ? vaultName : target.name;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xs),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              IconButton(
                tooltip: 'New note in $place',
                onPressed: onNewNote,
                icon: const Icon(PlumoIcons.newNote),
              ),
              IconButton(
                tooltip: 'New folder in $place',
                onPressed: onNewFolder,
                icon: const Icon(PlumoIcons.newFolder),
              ),
              IconButton(
                tooltip: 'Collapse all',
                onPressed: tree.collapseAll,
                icon: const Icon(PlumoIcons.collapseAll),
              ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: () => unawaited(tree.refresh()),
                icon: const Icon(PlumoIcons.refresh),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The vault name at the top of the sidebar; its menu switches vaults and
/// creates, adds, or removes them.
class _VaultSwitcher extends StatelessWidget {
  const _VaultSwitcher({
    required this.current,
    required this.vaults,
    required this.canOpenFolder,
    required this.onOpen,
    required this.onNewVault,
    required this.onOpenFolder,
    required this.onRemove,
    required this.onHideSidebar,
  });

  final VaultSummary? current;
  final List<VaultSummary> vaults;
  final bool canOpenFolder;
  final ValueChanged<VaultSummary> onOpen;
  final VoidCallback onNewVault;
  final VoidCallback onOpenFolder;
  final ValueChanged<VaultSummary> onRemove;
  final VoidCallback? onHideSidebar;

  @override
  Widget build(BuildContext context) {
    final PlumoDensity density = PlumoDensity.of(context);
    final VaultSummary? current = this.current;
    // Same side margins as the files row below, so the icons line up.
    return Container(
      height: density.barHeight,
      padding: const EdgeInsets.symmetric(horizontal: Space.xs),
      child: Row(
        children: <Widget>[
          Expanded(
            child: MenuAnchor(
              menuChildren: <Widget>[
                for (final VaultSummary vault in vaults)
                  MenuItemButton(
                    leadingIcon: Icon(
                      vault.available
                          ? PlumoIcons.vault
                          : PlumoIcons.vaultMissing,
                    ),
                    trailingIcon: vault.vault.id == current?.vault.id
                        ? const Icon(PlumoIcons.check)
                        : null,
                    onPressed: () => onOpen(vault),
                    child: Text(vault.vault.name),
                  ),
                // With no vault open, the empty state holds the one Create
                // a vault action; the menu then only switches.
                if (current != null) ...<Widget>[
                  if (vaults.isNotEmpty) const Divider(),
                  MenuItemButton(
                    leadingIcon: const Icon(PlumoIcons.add),
                    onPressed: onNewVault,
                    child: const Text('New vault'),
                  ),
                  if (canOpenFolder)
                    MenuItemButton(
                      leadingIcon: const Icon(PlumoIcons.folderOpen),
                      onPressed: onOpenFolder,
                      child: const Text('Open folder…'),
                    ),
                  const Divider(),
                ],
                if (current != null)
                  MenuItemButton(
                    leadingIcon: const Icon(PlumoIcons.removeFromList),
                    onPressed: () => onRemove(current),
                    child: Text('Remove "${current.vault.name}" from list'),
                  ),
              ],
              builder: (BuildContext context, MenuController menu, Widget? _) =>
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: PlumoColors.of(context).text,
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(horizontal: Space.m),
                    ),
                    onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                    child: Tooltip(
                      message: 'Switch vault',
                      child: Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              current?.vault.name ?? 'No vault',
                              overflow: TextOverflow.ellipsis,
                              style: PlumoTypography.of(context).title,
                            ),
                          ),
                          const SizedBox(width: Space.xs),
                          Icon(PlumoIcons.expand, size: density.iconSize),
                        ],
                      ),
                    ),
                  ),
            ),
          ),
          if (onHideSidebar != null)
            IconButton(
              tooltip: 'Hide sidebar',
              icon: const Icon(PlumoIcons.sidebar),
              onPressed: onHideSidebar,
            ),
        ],
      ),
    );
  }
}

/// The edge between the sidebar and the main area. Drag it, or focus it
/// and use the arrow keys, to resize the sidebar.
class _ResizeHandle extends StatefulWidget {
  const _ResizeHandle({required this.onResize});

  final ValueChanged<double> onResize;

  @override
  State<_ResizeHandle> createState() => _ResizeHandleState();
}

class _ResizeHandleState extends State<_ResizeHandle> {
  bool _active = false;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    return Semantics(
      label: 'Resize sidebar',
      slider: true,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.resizeColumn,
        onShowFocusHighlight: (bool on) => setState(() => _active = on),
        onShowHoverHighlight: (bool on) => setState(() => _active = on),
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.arrowLeft): _ResizeIntent(-1),
          SingleActivator(LogicalKeyboardKey.arrowRight): _ResizeIntent(1),
        },
        actions: <Type, Action<Intent>>{
          _ResizeIntent: CallbackAction<_ResizeIntent>(
            onInvoke: (_ResizeIntent intent) =>
                widget.onResize(intent.direction * Space.l),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (DragUpdateDetails d) =>
              widget.onResize(d.delta.dx),
          child: SizedBox(
            width: Space.xs + Strokes.hairline,
            child: Center(
              child: Container(
                width: _active ? Strokes.focus : Strokes.hairline,
                color: _active ? colors.accent : colors.border,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ResizeIntent extends Intent {
  const _ResizeIntent(this.direction);

  final int direction;
}
