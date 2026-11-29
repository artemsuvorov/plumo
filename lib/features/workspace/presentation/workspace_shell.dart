import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../links/application/link_updater.dart';
import '../../links/presentation/link_update_views.dart';
import '../../../app/layout_mode.dart';
import '../../../app/settings_page.dart';
import '../../sync/presentation/sync_panel.dart';
import '../../../design/design.dart';
import '../../commands/presentation/command.dart';
import '../../index/application/vault_index.dart';
import '../../index/domain/backlink.dart';
import '../../links/presentation/backlinks_view.dart';
import '../../markdown/domain/tag_name.dart';
import '../../commands/presentation/command_palette.dart';
import '../../search/domain/title_search.dart';
import '../../search/presentation/search_panel.dart';
import '../../notes/application/note_service.dart';
import '../../notes/domain/entry_name.dart';
import '../../notes/presentation/note_pane.dart';
import '../../settings/application/settings_controller.dart';
import '../../vaults/application/vault_service.dart';
import '../../vaults/domain/vault.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../../vaults/presentation/deletion_dialog.dart';
import '../../vaults/presentation/folder_picker_dialog.dart';
import '../../vaults/presentation/vault_list_page.dart';
import '../../vaults/presentation/vault_list_view_model.dart';
import 'folder_tree_controller.dart';
import 'folder_tree_view.dart';
import 'note_tab_strip.dart';
import '../domain/workspace_layout_store.dart';
import '../domain/workspace_snapshot.dart';
import 'workspace_keys.dart';
import 'workspace_layout.dart';
import 'workspace_tabs.dart';
import '../../sync/application/conflict_state.dart';
import '../../sync/presentation/vault_marks.dart';

/// How long after a change the layout is saved.
const Duration _saveDelay = Duration(milliseconds: 500);

/// Widths the sidebar may be resized to.
const double _minSidebar = 220;
const double _maxSidebar = 360;
const double _defaultSidebar = 260;
const double _minPanel = 220;
const double _maxPanel = 480;
const double _defaultPanel = 300;

/// The Windows workspace: one persistent screen with the vault switcher
/// and folder tree in a sidebar and the open notes as tabs in the main
/// area.
///
/// Every tab keeps its pane alive, so switching tabs keeps mode, scroll,
/// selection, and undo. Closing a tab and switching or removing the vault
/// go through [NotePaneState.prepareToLeave], so a note whose edits cannot
/// be saved is never dropped without the user's decision. On a narrow
/// window the sidebar becomes an overlay.
class WorkspaceShell extends StatefulWidget {
  const WorkspaceShell({
    super.key,
    required this.vaults,
    required this.settings,
    this.pickDirectory,
    this.layoutStore,
  });

  final VaultListViewModel vaults;
  final SettingsController settings;
  final DirectoryPicker? pickDirectory;

  /// Where each vault's layout is saved; without it, it lasts the session.
  final WorkspaceLayoutStore? layoutStore;

  @override
  State<WorkspaceShell> createState() => _WorkspaceShellState();
}

class _WorkspaceShellState extends State<WorkspaceShell> {
  final GlobalKey<ScaffoldState> _scaffold = GlobalKey<ScaffoldState>();

  /// Holds keyboard focus when nothing inside does. When the main area
  /// changes, the control that had focus (often the editor) goes away;
  /// focus is taken back here so the shortcuts keep working.
  ///
  /// It is a focus scope: when the focused control inside goes away (a
  /// closed note, a finished inline rename), focus stays in the workspace
  /// instead of falling back above it, where its shortcuts are not seen.
  final FocusScopeNode _shellFocus = FocusScopeNode(debugLabel: 'workspace');
  late final StreamSubscription<VaultId> _openRequests;

  /// Splits and tab groups of the main area; one pane per tab, kept alive
  /// while the tab is open.
  final WorkspaceLayout _layout = WorkspaceLayout();

  /// The mode a restored or split tab opens in, by tab id.
  final Map<int, EditorMode> _initialModes = <int, EditorMode>{};

  /// Saving the layout: shortly after a change, and when leaving.
  Timer? _saveTimer;
  bool _restoring = false;
  bool _saveProblemShown = false;
  late final AppLifecycleListener _lifecycle;

  WorkspaceLayoutStore get _store => widget.layoutStore ?? _sessionLayoutStore;
  final WorkspaceLayoutStore _sessionLayoutStore =
      InMemoryWorkspaceLayoutStore();

  /// Every open tab, in every group.
  List<NoteTab> get _allTabs => <NoteTab>[
    for (final GroupNode group in _layout.groups) ...group.tabs.tabs,
  ];
  final Map<int, GlobalKey<NotePaneState>> _panes =
      <int, GlobalKey<NotePaneState>>{};
  final Map<int, ValueNotifier<PaneStatus>> _statuses =
      <int, ValueNotifier<PaneStatus>>{};

  VaultSummary? _vault;
  NoteService? _notes;
  FolderTreeController? _tree;
  VaultPath? _renaming;

  /// The tab whose title is being edited in place.
  int? _renamingTab;

  /// The note of the active tab.
  VaultPath? get _openNote => _layout.activeTab?.path;
  bool _showSettings = false;
  bool _creatingVault = false;
  bool _sidebarVisible = true;
  double _sidebarWidth = _defaultSidebar;

  /// The right-hand panel with the active note's backlinks.
  bool _panelVisible = false;
  double _panelWidth = _defaultPanel;
  bool _startPending = true;
  bool _narrow = false;

  VaultListViewModel get _vaults => widget.vaults;

  @override
  void initState() {
    super.initState();
    _vaults.addListener(_onVaults);
    _openRequests = _vaults.openRequests.listen(
      (VaultId id) => unawaited(_openVaultWithId(id)),
    );
    _layout.addListener(_onLayout);
    _lifecycle = AppLifecycleListener(
      onHide: () => unawaited(_saveLayoutNow()),
      onExitRequested: () async {
        await _saveLayoutNow();
        return AppExitResponse.exit;
      },
    );
    _startIfLoaded();
  }

  /// Keeps one pane key and one status per open tab, and saves soon.
  void _onLayout() {
    final Set<int> open = <int>{for (final NoteTab tab in _allTabs) tab.id};
    for (final int id in _panes.keys.toList()) {
      if (!open.contains(id)) {
        _panes.remove(id);
        final ValueNotifier<PaneStatus>? status = _statuses.remove(id);
        // Disposed once the pane that writes to it is gone.
        WidgetsBinding.instance.addPostFrameCallback((_) => status?.dispose());
      }
    }
    for (final int id in open) {
      _panes.putIfAbsent(id, GlobalKey<NotePaneState>.new);
      _statuses.putIfAbsent(id, () {
        // A tab's mode is part of the layout.
        return ValueNotifier<PaneStatus>(const PaneStatus())
          ..addListener(_scheduleSave);
      });
    }
    _initialModes.removeWhere((int id, _) => !open.contains(id));
    _scheduleSave();
    if (mounted) {
      setState(() {});
    }
  }

  void _scheduleSave() {
    if (_restoring || _vault == null) {
      return;
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDelay, () => unawaited(_saveLayoutNow()));
  }

  /// Saves the current vault's layout now. A failure is shown once per
  /// session; the layout keeps working.
  Future<void> _saveLayoutNow() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final VaultSummary? vault = _vault;
    if (vault == null || _restoring) {
      return;
    }
    final WorkspaceSnapshot snapshot = _layout.snapshot(
      modeOf: (int id) {
        final PaneStatus? status = _statuses[id]?.value;
        return status != null && status.loaded ? status.mode : null;
      },
      sidebarWidth: _sidebarWidth,
      sidebarVisible: _sidebarVisible,
      panelWidth: _panelWidth,
      panelVisible: _panelVisible,
    );
    try {
      await _store.save(vault.vault.id, snapshot);
    } on LayoutNotSaved catch (failure) {
      if (!_saveProblemShown) {
        _saveProblemShown = true;
        _showMessage('The layout could not be saved: ${failure.message}.');
      }
    }
  }

  /// Restores [vault]'s saved layout, without notes that are gone.
  Future<void> _restoreLayout(VaultSummary vault, NoteService notes) async {
    final LayoutLoad loaded = await _store.load(vault.vault.id);
    if (loaded.problem case final String problem) {
      _showMessage(problem);
    }
    final WorkspaceSnapshot? saved = loaded.snapshot;
    if (saved == null || !mounted) {
      return;
    }
    final Set<VaultPath> existing = <VaultPath>{};
    for (final VaultPath path in saved.paths.toSet()) {
      try {
        final VaultEntry? entry = await notes.storage.stat(path);
        if (entry != null && !entry.isDirectory) {
          existing.add(path);
        }
      } on StorageFailure {
        // Unreadable now: left out of the restored layout.
      }
    }
    if (!mounted || _vault != vault) {
      return;
    }
    _restoring = true;
    final Map<int, EditorMode> modes = _layout.restore(
      saved.keeping(existing.contains),
    );
    _initialModes.addAll(modes);
    setState(() {
      _sidebarWidth = (saved.sidebarWidth ?? _defaultSidebar).clamp(
        _minSidebar,
        _maxSidebar,
      );
      _sidebarVisible = saved.sidebarVisible;
      _panelWidth = (saved.panelWidth ?? _defaultPanel).clamp(
        _minPanel,
        _maxPanel,
      );
      _panelVisible = saved.panelVisible;
    });
    _restoring = false;
    final VaultPath? active = _layout.activeTab?.path;
    if (active != null) {
      unawaited(_tree?.select(active));
    }
  }

  @override
  void dispose() {
    _shellFocus.dispose();
    _vaults.removeListener(_onVaults);
    unawaited(_openRequests.cancel());
    _lifecycle.dispose();
    unawaited(_saveLayoutNow());
    _layout
      ..removeListener(_onLayout)
      ..dispose();
    for (final ValueNotifier<PaneStatus> status in _statuses.values) {
      status.dispose();
    }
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

  /// Saves and lets go of the note in tab [id]. False when the user chose
  /// to stay with a note that could not be saved.
  Future<bool> _leaveTab(int id) async {
    final NotePaneState? pane = _panes[id]?.currentState;
    return pane == null || await pane.prepareToLeave();
  }

  /// Lets go of every open note, for switching or removing the vault. Stops
  /// at the first note the user wants to stay with, and shows it.
  Future<bool> _leaveAll() async {
    for (final NoteTab tab in _allTabs) {
      _layout.activateTab(tab.id);
      if (!await _leaveTab(tab.id)) {
        return false;
      }
    }
    return true;
  }

  Future<void> _openVault(VaultSummary summary) async {
    if (!summary.available) {
      _showMessage(
        'The folder of "${summary.vault.name}" is missing or cannot be read: '
        '${summary.locationLabel}',
      );
      return;
    }
    if (!await _leaveAll()) {
      return;
    }
    await _saveLayoutNow();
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
        // Conflict and "not synced" marks of the open vault (M6).
        VaultMarks.maybeOf(context)?.show(
          load: () => readConflictState(value.storage),
          sync: SyncScope.maybeOf(context)?.of(summary.vault.id),
        );
        setState(() {
          _vault = summary;
          _notes = value;
          _tree = tree;
          _renaming = null;
          _renamingTab = null;
          _showSettings = false;
        });
        _layout.clear();
        old?.dispose();
        await tree.refresh();
        await _restoreLayout(summary, value);
        // The vault just used moves to the top of the switcher.
        await _vaults.load();
    }
  }

  /// Gets a remote vault as a new vault here, then opens it (F4).
  Future<void> _import(
    Future<Vault?> Function(BuildContext) importVault,
  ) async {
    final Vault? vault = await importVault(context);
    if (vault != null && mounted) {
      await _openVaultWithId(vault.id);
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
        if (mounted) {
          offerSyncForNewVault(context, value);
        }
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
    if (confirmed != true || !await _leaveAll()) {
      return;
    }
    await _saveLayoutNow();
    if (!mounted) {
      return;
    }
    final FolderTreeController? old = _tree;
    VaultMarks.maybeOf(context)?.clear();
    setState(() {
      _vault = null;
      _notes = null;
      _tree = null;
    });
    _layout.clear();
    old?.dispose();
    _report(await _vaults.removeVault(summary.vault.id));
  }

  /// Shows [path] in its tab, opening one if needed.
  /// Shows [path] in the active group, scrolled to [heading] (an anchor
  /// from a link) when given.
  Future<void> _showNote(VaultPath path, {String? heading}) async {
    setState(() => _showSettings = false);
    _layout.open(path);
    if (heading != null) {
      // The tab's pane exists after the next frame; it shows the heading
      // as soon as its note is loaded.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final NoteTab? tab = _layout.activeTab;
        if (tab != null && tab.path == path) {
          _panes[tab.id]?.currentState?.revealHeading(heading);
        }
      });
    }
    unawaited(_tree?.select(path));
    if (_narrow) {
      _scaffold.currentState?.closeDrawer();
    }
  }

  /// Closes tab [id] once its note is saved or the user let it go.
  Future<void> _closeTab(int id) async {
    if (!await _leaveTab(id) || !mounted) {
      return;
    }
    _layout.closeTab(id);
    _shellFocus.requestFocus();
  }

  /// Closes the active tab (Ctrl+W).
  Future<void> _closeNote() async {
    final NoteTab? active = _layout.activeTab;
    if (active != null && !_showSettings) {
      await _closeTab(active.id);
    }
  }

  /// Closes the other tabs of [keep]'s group.
  Future<void> _closeOthers(NoteTab keep) async {
    final GroupNode? group = _layout.groupOf(keep.id);
    for (final NoteTab tab in group?.tabs.tabs ?? const <NoteTab>[]) {
      if (tab.id != keep.id) {
        _layout.activateTab(tab.id);
        if (!await _leaveTab(tab.id)) {
          return;
        }
        _layout.closeTab(tab.id);
      }
    }
    _layout.activateTab(keep.id);
  }

  /// Opens [tab]'s note in a new group beside or below its own.
  void _split(NoteTab tab, SplitAxis axis, {EditorMode? mode}) {
    _layout.activateTab(tab.id);
    final NoteTab? added = _layout.split(axis);
    if (added == null) {
      return;
    }
    final EditorMode? current = _statuses[tab.id]?.value.mode;
    final EditorMode? opening = mode ?? current;
    if (opening != null) {
      _initialModes[added.id] = opening;
    }
    setState(() => _showSettings = false);
  }

  /// Source on the left, Reading on the right, for the active note.
  void _sourceBesideReading() {
    final NoteTab? tab = _layout.activeTab;
    if (tab == null) {
      return;
    }
    _panes[tab.id]?.currentState?.setMode(EditorMode.source);
    _split(tab, SplitAxis.horizontal, mode: EditorMode.reading);
  }

  void _splitActive(SplitAxis axis) {
    final NoteTab? tab = _layout.activeTab;
    if (tab != null && !_showSettings) {
      _split(tab, axis);
    }
  }

  void _reopenClosed() {
    final NoteTab? tab = _layout.reopenClosed();
    if (tab != null) {
      setState(() => _showSettings = false);
      unawaited(_tree?.select(tab.path));
    }
  }

  Future<String?> _renameTab(NoteTab tab, String title) async {
    final FolderTreeController? tree = _tree;
    if (tree == null) {
      return null;
    }
    final VaultActionResult<VaultPath> renamed = await tree.rename(
      tab.path,
      title,
    );
    return switch (renamed) {
      VaultActionFailed<VaultPath>(:final String message) => message,
      VaultActionDone<VaultPath>() => null,
    };
  }

  List<ContextMenuEntry> _tabMenu(NoteTab tab) => <ContextMenuEntry>[
    ContextMenuAction(
      label: 'Rename',
      shortcut: shortcutLabel(WorkspaceKeys.rename),
      icon: PlumoIcons.rename,
      onSelected: () => setState(() {
        _layout.activateTab(tab.id);
        _renamingTab = tab.id;
      }),
    ),
    const ContextMenuDivider(),
    ContextMenuAction(
      label: 'Split right',
      shortcut: shortcutLabel(WorkspaceKeys.splitRight),
      icon: PlumoIcons.splitRight,
      onSelected: () => _split(tab, SplitAxis.horizontal),
    ),
    ContextMenuAction(
      label: 'Split down',
      shortcut: shortcutLabel(WorkspaceKeys.splitDown),
      icon: PlumoIcons.splitDown,
      onSelected: () => _split(tab, SplitAxis.vertical),
    ),
    ContextMenuAction(
      label: 'Source beside Reading',
      icon: PlumoIcons.sourceBesideReading,
      onSelected: () {
        _layout.activateTab(tab.id);
        _sourceBesideReading();
      },
    ),
    const ContextMenuDivider(),
    ContextMenuAction(
      label: 'Copy path',
      icon: PlumoIcons.copy,
      onSelected: () => unawaited(_copyPath(tab.path)),
    ),
    ContextMenuAction(
      label: 'Copy relative path',
      icon: PlumoIcons.copy,
      onSelected: () => unawaited(_copyPath(tab.path, relative: true)),
    ),
    if (_vaults.canReveal)
      ContextMenuAction(
        label: 'Show in Explorer',
        icon: PlumoIcons.reveal,
        onSelected: () => unawaited(_reveal(tab.path)),
      ),
    const ContextMenuDivider(),
    ContextMenuAction(
      label: 'Close',
      shortcut: shortcutLabel(WorkspaceKeys.closeTab),
      icon: PlumoIcons.close,
      onSelected: () => unawaited(_closeTab(tab.id)),
    ),
    ContextMenuAction(
      label: 'Close others',
      icon: PlumoIcons.closeOthers,
      onSelected: () => unawaited(_closeOthers(tab)),
    ),
    if (_layout.activeGroup.tabs.canReopen)
      ContextMenuAction(
        label: 'Reopen closed tab',
        shortcut: shortcutLabel(WorkspaceKeys.reopenTab),
        icon: PlumoIcons.reopen,
        onSelected: _reopenClosed,
      ),
  ];

  void _toggleActiveReading() {
    final NoteTab? active = _layout.activeTab;
    if (active != null && !_showSettings) {
      _panes[active.id]?.currentState?.toggleReading();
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
      case TreeAction.copyPath:
        await _copyPath(row.path);
      case TreeAction.copyRelativePath:
        await _copyPath(row.path, relative: true);
      case TreeAction.reveal:
        await _reveal(row.path);
      case TreeAction.delete:
        await _delete(row);
    }
  }

  /// Copies where [path] is: the full system path, or the path inside
  /// the vault.
  Future<void> _copyPath(VaultPath path, {bool relative = false}) async {
    final VaultSummary? vault = _vault;
    if (vault == null) {
      return;
    }
    final String text = relative
        ? path.toString()
        : _vaults.describeEntry(vault.vault, path);
    await Clipboard.setData(ClipboardData(text: text));
    _showMessage('Copied $text');
  }

  /// Shows [path] selected in Explorer.
  Future<void> _reveal(VaultPath path) async {
    final VaultSummary? vault = _vault;
    if (vault != null) {
      _report(await _vaults.reveal(vault.vault, path));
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
    _scheduleSave();
  }

  /// Shows or hides the backlinks panel (Ctrl+Shift+B).
  void _togglePanel() {
    setState(() => _panelVisible = !_panelVisible);
    _scheduleSave();
  }

  void _closeSettings() {
    if (_showSettings) {
      setState(() => _showSettings = false);
    }
  }

  /// Settings cover the tabs in the main area; the tabs stay open behind
  /// them.
  Future<void> _openSettings() async {
    if (_showSettings) {
      return;
    }
    setState(() => _showSettings = true);
    _shellFocus.requestFocus();
    if (_narrow) {
      _scaffold.currentState?.closeDrawer();
    }
  }

  /// Everything the workspace can do from the keyboard and the command
  /// palette, for the state shown now. Keys come from [WorkspaceKeys].
  List<Command> _commands() {
    final bool vault = _tree != null;
    final NoteTab? tab = _showSettings ? null : _layout.activeTab;
    final bool hasTab = tab != null;
    NotePaneState? pane() => tab == null ? null : _panes[tab.id]?.currentState;
    return <Command>[
      Command(
        id: 'note.new',
        label: 'New note',
        icon: PlumoIcons.newNote,
        shortcuts: const <SingleActivator>[WorkspaceKeys.newNote],
        enabled: vault,
        run: () => unawaited(_newNote()),
      ),
      Command(
        id: 'folder.new',
        label: 'New folder',
        icon: PlumoIcons.newFolder,
        shortcuts: const <SingleActivator>[WorkspaceKeys.newFolder],
        enabled: vault,
        run: () => unawaited(_newFolder()),
      ),
      Command(
        id: 'entry.rename',
        label: 'Rename',
        icon: PlumoIcons.rename,
        shortcuts: const <SingleActivator>[WorkspaceKeys.rename],
        enabled: vault && (_openNote ?? _tree?.selected) != null,
        run: _renameSelected,
      ),
      Command(
        id: 'note.save',
        label: 'Save now',
        icon: PlumoIcons.saved,
        shortcuts: const <SingleActivator>[WorkspaceKeys.save],
        enabled: hasTab,
        run: () => pane()?.saveNow(),
      ),
      Command(
        id: 'note.find',
        label: 'Find in note',
        icon: PlumoIcons.search,
        shortcuts: const <SingleActivator>[WorkspaceKeys.findInNote],
        enabled: hasTab,
        run: () => pane()?.openFind(),
      ),
      Command(
        id: 'note.toggleReading',
        label: 'Switch between reading and editing',
        icon: PlumoIcons.read,
        shortcuts: const <SingleActivator>[WorkspaceKeys.toggleReading],
        enabled: hasTab,
        run: _toggleActiveReading,
      ),
      for (final EditorMode mode in EditorMode.values)
        Command(
          id: 'note.mode.${mode.name}',
          label: 'Show as ${mode.label}',
          icon: mode.isEditing ? PlumoIcons.edit : PlumoIcons.read,
          enabled: hasTab,
          run: () => pane()?.setMode(mode),
        ),
      if (_notes?.catalog case final VaultIndex index)
        Command(
          id: 'vault.rebuildIndex',
          label: 'Rebuild search index',
          icon: PlumoIcons.refresh,
          run: () => unawaited(_rebuildIndex(index)),
        ),
      Command(
        id: 'note.copyPath',
        label: 'Copy path of this note',
        icon: PlumoIcons.copy,
        enabled: hasTab,
        run: () => unawaited(_copyPath(tab!.path)),
      ),
      Command(
        id: 'note.copyRelativePath',
        label: 'Copy relative path of this note',
        icon: PlumoIcons.copy,
        enabled: hasTab,
        run: () => unawaited(_copyPath(tab!.path, relative: true)),
      ),
      Command(
        id: 'note.reveal',
        label: 'Show this note in Explorer',
        icon: PlumoIcons.reveal,
        enabled: hasTab && _vaults.canReveal,
        run: () => unawaited(_reveal(tab!.path)),
      ),
      Command(
        id: 'tab.close',
        label: 'Close tab',
        icon: PlumoIcons.close,
        shortcuts: const <SingleActivator>[WorkspaceKeys.closeTab],
        enabled: hasTab,
        run: () => unawaited(_closeNote()),
      ),
      Command(
        id: 'tab.closeOthers',
        label: 'Close other tabs',
        icon: PlumoIcons.closeOthers,
        enabled: hasTab && _layout.activeGroup.tabs.tabs.length > 1,
        run: () => unawaited(_closeOthers(tab!)),
      ),
      Command(
        id: 'tab.next',
        label: 'Next tab',
        shortcuts: WorkspaceKeys.nextTab,
        enabled: hasTab,
        inPalette: false,
        run: () => _layout.cycle(),
      ),
      Command(
        id: 'tab.previous',
        label: 'Previous tab',
        shortcuts: WorkspaceKeys.previousTab,
        enabled: hasTab,
        inPalette: false,
        run: () => _layout.cycle(-1),
      ),
      Command(
        id: 'tab.reopen',
        label: 'Reopen closed tab',
        icon: PlumoIcons.reopen,
        shortcuts: const <SingleActivator>[WorkspaceKeys.reopenTab],
        enabled: vault && _layout.activeGroup.tabs.canReopen,
        run: _reopenClosed,
      ),
      Command(
        id: 'split.right',
        label: 'Split right',
        icon: PlumoIcons.splitRight,
        shortcuts: const <SingleActivator>[WorkspaceKeys.splitRight],
        enabled: hasTab,
        run: () => _splitActive(SplitAxis.horizontal),
      ),
      Command(
        id: 'split.down',
        label: 'Split down',
        icon: PlumoIcons.splitDown,
        shortcuts: const <SingleActivator>[WorkspaceKeys.splitDown],
        enabled: hasTab,
        run: () => _splitActive(SplitAxis.vertical),
      ),
      Command(
        id: 'split.sourceBesideReading',
        label: 'Source beside Reading',
        icon: PlumoIcons.sourceBesideReading,
        enabled: hasTab,
        run: _sourceBesideReading,
      ),
      Command(
        id: 'sidebar.toggle',
        label: 'Show or hide the sidebar',
        icon: PlumoIcons.sidebar,
        shortcuts: const <SingleActivator>[WorkspaceKeys.toggleSidebar],
        run: _toggleSidebar,
      ),
      Command(
        id: 'backlinks.toggle',
        label: 'Show or hide backlinks',
        icon: PlumoIcons.backlinks,
        shortcuts: const <SingleActivator>[WorkspaceKeys.toggleBacklinks],
        enabled: !_narrow,
        run: _togglePanel,
      ),
      Command(
        id: 'settings.open',
        label: 'Open settings',
        icon: PlumoIcons.settings,
        shortcuts: const <SingleActivator>[WorkspaceKeys.settings],
        enabled: !_showSettings,
        run: () => unawaited(_openSettings()),
      ),
      Command(
        id: 'search.notes',
        label: 'Search notes',
        icon: PlumoIcons.search,
        shortcuts: const <SingleActivator>[WorkspaceKeys.search],
        enabled: vault,
        run: _openSearch,
      ),
      Command(
        id: 'search.tags',
        label: 'Find by tag',
        icon: PlumoIcons.tag,
        enabled: vault,
        run: () => _openSearch(query: '#'),
      ),
      Command(
        id: 'note.quickOpen',
        label: 'Quick open a note',
        icon: PlumoIcons.note,
        shortcuts: WorkspaceKeys.quickOpen,
        enabled: vault,
        run: () => unawaited(_quickOpen()),
      ),
      Command(
        id: 'palette.open',
        label: 'Command palette',
        shortcuts: const <SingleActivator>[WorkspaceKeys.commandPalette],
        inPalette: false,
        run: () => unawaited(_openPalette()),
      ),
      // Escape leaves Settings, as it leaves inline fields and menus.
      Command(
        id: 'settings.close',
        label: 'Close settings',
        shortcuts: const <SingleActivator>[WorkspaceKeys.leave],
        enabled: _showSettings,
        inPalette: false,
        run: _closeSettings,
      ),
    ];
  }

  /// Empties the vault's index and builds it again from the notes, as the
  /// user may ask when it seems wrong. Notes stay usable meanwhile.
  Future<void> _rebuildIndex(VaultIndex index) async {
    _showMessage('Rebuilding the search index.');
    await index.rebuild();
    if (mounted) {
      _showMessage('The search index is rebuilt.');
    }
  }

  /// Finds a note by title and opens it in the active group.
  Future<void> _quickOpen() async {
    final FolderTreeController? tree = _tree;
    if (tree == null || _paletteOpen) {
      return;
    }
    _paletteOpen = true;
    try {
      final List<VaultPath> notes;
      try {
        notes = await tree.notes.catalog.notes();
      } on StorageFailure catch (error) {
        _showMessage(error.message);
        return;
      }
      if (!mounted) {
        return;
      }
      final VaultPath? chosen = await showQuickPick<VaultPath>(
        context,
        hint: 'Find a note by title',
        nothingFound: 'No note has that title',
        search: (String query) => <QuickPickItem<VaultPath>>[
          for (final TitleMatch match in matchTitles(notes, query).take(200))
            QuickPickItem<VaultPath>(
              value: match.note,
              label: match.title,
              icon: PlumoIcons.note,
              detail: match.note.parent.isRoot
                  ? ''
                  : match.note.parent.toString(),
              matched: match.ranges,
            ),
        ],
      );
      if (chosen != null && mounted) {
        await _showNote(chosen);
      }
    } finally {
      _paletteOpen = false;
    }
  }

  bool _paletteOpen = false;

  /// Whether the sidebar shows the search panel instead of the tree.
  bool _searching = false;
  final GlobalKey<SearchPanelState> _searchPanel =
      GlobalKey<SearchPanelState>();

  /// What a search panel that is not open yet starts with.
  String _searchQuery = '';

  /// Shows the search panel in the sidebar (the sidebar too, if hidden),
  /// with the keyboard in its field, searching for [query] when given:
  /// `#` lists tags, `#tag` finds the notes with that tag.
  void _openSearch({String? query}) {
    if (_tree == null) {
      return;
    }
    if (_narrow) {
      _scaffold.currentState?.openDrawer();
    }
    setState(() {
      _searching = true;
      _sidebarVisible = true;
      _searchQuery = query ?? '';
    });
    final SearchPanelState? panel = _searchPanel.currentState;
    if (panel != null && query != null) {
      panel.searchFor(query);
    }
    panel?.focus();
  }

  void _closeSearch() {
    setState(() => _searching = false);
    _shellFocus.requestFocus();
  }

  /// Shows the command palette and runs what was chosen once it is gone.
  Future<void> _openPalette() async {
    if (_paletteOpen) {
      return;
    }
    _paletteOpen = true;
    final Command? chosen = await showCommandPalette(
      context,
      commands: _commands(),
    );
    _paletteOpen = false;
    if (chosen == null || !mounted) {
      return;
    }
    // The palette was built from the state when it opened; run the
    // command as it is now.
    for (final Command command in _commands()) {
      if (command.id == chosen.id && command.enabled) {
        command.run();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: shortcutBindings(_commands),
      // Holds focus when nothing inside does, so the shortcuts work from
      // the start.
      child: FocusScope(
        node: _shellFocus,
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
                        label: 'Resize sidebar',
                        onResize: (double delta) => setState(
                          () => _sidebarWidth = (_sidebarWidth + delta).clamp(
                            _minSidebar,
                            _maxSidebar,
                          ),
                        ),
                      ),
                    ],
                    Expanded(child: main),
                    if (_panelVisible) ...<Widget>[
                      _ResizeHandle(
                        label: 'Resize backlinks',
                        // The handle is on the panel's left: dragging left
                        // widens it.
                        onResize: (double delta) {
                          setState(
                            () => _panelWidth = (_panelWidth - delta).clamp(
                              _minPanel,
                              _maxPanel,
                            ),
                          );
                          _scheduleSave();
                        },
                      ),
                      SizedBox(width: _panelWidth, child: _backlinksPanel()),
                    ],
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

  /// Opens the backlinks panel; shown at the end of the active group's tab
  /// strip while the panel is hidden.
  Widget? _backlinksButton() => _narrow || _panelVisible
      ? null
      : IconButton(
          tooltip: 'Show backlinks',
          icon: const Icon(PlumoIcons.backlinks),
          onPressed: _togglePanel,
        );

  /// The active note's backlinks, from the vault's index.
  Widget _backlinksPanel() {
    final PlumoColors colors = PlumoColors.of(context);
    final VaultPath? note = _openNote;
    final NoteService? notes = _notes;
    return ColoredBox(
      color: colors.chrome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          BarStrip(
            child: Row(
              children: <Widget>[
                const Expanded(
                  child: Text(
                    'Backlinks',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: 'Hide backlinks',
                  icon: const Icon(PlumoIcons.close),
                  onPressed: _togglePanel,
                ),
              ],
            ),
          ),
          Expanded(
            child: note == null || notes == null
                ? Padding(
                    padding: const EdgeInsets.all(Space.l),
                    child: Text(
                      'Open a note to see the notes that link to it.',
                      style: TextStyle(color: colors.textMuted),
                    ),
                  )
                : BacklinksView(
                    index: switch (notes.catalog) {
                      final VaultIndex index => index,
                      _ => null,
                    },
                    note: note,
                    onOpen: (Backlink link) =>
                        unawaited(_showNote(link.source)),
                  ),
          ),
        ],
      ),
    );
  }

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
            importLabel: SyncScope.scopeOf(context)?.importLabel,
            onImport: switch (SyncScope.scopeOf(context)?.importVault) {
              final Future<Vault?> Function(BuildContext) importVault =>
                () => unawaited(_import(importVault)),
              null => null,
            },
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
          if (tree != null && !_searching)
            _FilesBar(
              tree: tree,
              vaultName: _vault?.vault.name ?? '',
              onNewNote: () => unawaited(_newNote()),
              onNewFolder: () => unawaited(_newFolder()),
              onSearch: _openSearch,
            ),
          Expanded(
            child: tree == null
                ? const SizedBox.shrink()
                : _searching
                ? SearchPanel(
                    key: _searchPanel,
                    initialQuery: _searchQuery,
                    index: switch (tree.notes.catalog) {
                      final VaultIndex index => index,
                      _ => null,
                    },
                    onOpen: (VaultPath path) => unawaited(_showNote(path)),
                    onClose: _closeSearch,
                  )
                : FolderTreeView(
                    tree: tree,
                    openNote: _showSettings ? null : _openNote,
                    renaming: _renaming,
                    onOpenNote: (VaultPath path) => unawaited(_showNote(path)),
                    onAction: (TreeRow row, TreeAction action) =>
                        unawaited(_onTreeAction(row, action)),
                    onRename: _rename,
                    onRenameDone: () => setState(() => _renaming = null),
                    canReveal: _vaults.canReveal,
                  ),
          ),
          // Sync status and actions of a bound vault (M6).
          if (_vault case final VaultSummary v) SyncPanel(vault: v.vault.id),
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
    final bool showLayout = notes != null && !_layout.isEmpty;
    final LinkUpdater? linkUpdates = notes?.linkUpdates;
    return Material(
      color: PlumoColors.of(context).canvas,
      child: Column(
        children: <Widget>[
          // Link updates waiting for a decision (ADR-013), once per vault.
          if (linkUpdates != null)
            LinkUpdateNotice(key: ObjectKey(linkUpdates), updater: linkUpdates),
          // Links a rename or move broke (ADR-011, section 8).
          if (notes != null && linkUpdates != null)
            LinkUpdateOfferBar(key: ObjectKey(notes), notes: notes),
          Expanded(
            child: Stack(
              children: <Widget>[
                if (showLayout)
                  // Hidden, not removed, under Settings: the notes stay open.
                  Offstage(
                    offstage: _showSettings,
                    child: _buildNode(_layout.root, notes, firstGroup: true),
                  ),
                if (_showSettings) _settingsView(),
                if (!_showSettings && !showLayout) _emptyView(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A split shows its two sides; a group shows its tabs and notes.
  Widget _buildNode(
    LayoutNode node,
    NoteService notes, {
    required bool firstGroup,
  }) {
    switch (node) {
      case SplitNode(
        :final SplitAxis axis,
        :final double ratio,
        :final LayoutNode first,
        :final LayoutNode second,
      ):
        return SplitView(
          axis: axis == SplitAxis.horizontal ? Axis.horizontal : Axis.vertical,
          ratio: ratio,
          label: axis == SplitAxis.horizontal
              ? 'Resize left and right'
              : 'Resize top and bottom',
          onRatioChanged: (double r) => _layout.setRatio(node.id, r),
          first: _buildNode(first, notes, firstGroup: firstGroup),
          second: _buildNode(second, notes, firstGroup: false),
        );
      case GroupNode():
        return _buildGroup(node, notes, firstGroup: firstGroup);
    }
  }

  Widget _buildGroup(
    GroupNode group,
    NoteService notes, {
    required bool firstGroup,
  }) {
    final WorkspaceTabs tabs = group.tabs;
    final List<NoteTab> list = tabs.tabs;
    final NoteTab? active = tabs.active;
    final bool groupActive = group.id == _layout.activeGroup.id;
    return Listener(
      // Clicking anywhere in a group makes it the active one.
      onPointerDown: (_) => _layout.activateGroup(group.id),
      child: Column(
        children: <Widget>[
          if (list.isNotEmpty)
            NoteTabStrip(
              tabs: tabs,
              groupActive: groupActive,
              statusOf: (int id) => _statuses[id]!,
              renamingTab: _renamingTab,
              // Show sidebar sits at the top left, in the first group only.
              leading: firstGroup ? _sidebarButton() : null,
              trailing: groupActive ? _backlinksButton() : null,
              onActivate: (NoteTab tab) {
                _layout.activateTab(tab.id);
                unawaited(_tree?.select(tab.path));
              },
              onClose: (NoteTab tab) => unawaited(_closeTab(tab.id)),
              onStartRename: (NoteTab tab) =>
                  setState(() => _renamingTab = tab.id),
              onRename: _renameTab,
              onRenameDone: () => setState(() => _renamingTab = null),
              menuOf: _tabMenu,
              onSetMode: (EditorMode mode) {
                if (active != null) {
                  _panes[active.id]?.currentState?.setMode(mode);
                }
              },
            ),
          Expanded(
            child: list.isEmpty
                ? const SizedBox.shrink()
                : IndexedStack(
                    index: active == null
                        ? 0
                        : list.indexWhere((NoteTab t) => t.id == active.id),
                    children: <Widget>[
                      for (final NoteTab tab in list) _paneFor(tab, notes),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _paneFor(NoteTab tab, NoteService notes) => NotePane(
    key: _panes[tab.id],
    notes: notes,
    path: tab.path,
    initialMode: _initialModes[tab.id],
    showHeader: false,
    status: _statuses[tab.id],
    onOpenNote: (VaultPath note, {String? heading}) =>
        unawaited(_showNote(note, heading: heading)),
    onOpenTag: (Tag tag) => _openSearch(query: '#${tag.name}'),
    onGone: () {
      _layout.removeWithin(tab.path);
      _shellFocus.requestFocus();
    },
    onPathChanged: (VaultPath path) {
      final NoteTab? current = _allTabs
          .where((NoteTab t) => t.id == tab.id)
          .firstOrNull;
      if (current != null) {
        _layout.retarget(current.path, path);
      }
      unawaited(
        _tree?.refresh().then((_) {
          if (_layout.activeTab?.id == tab.id) {
            return _tree?.select(path);
          }
        }),
      );
    },
  );

  Widget _settingsView() => Material(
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

  /// No tabs: no header either; only Show sidebar when it is hidden.
  Widget _emptyView() {
    final Widget? sidebarButton = _sidebarButton();
    return Stack(
      children: <Widget>[
        Positioned.fill(child: _emptyState()),
        if (sidebarButton != null)
          Positioned(left: Space.xs, top: Space.xs, child: sidebarButton),
      ],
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
              if (SyncScope.scopeOf(context) case SyncScope(
                :final Future<Vault?> Function(BuildContext) importVault,
                :final String importLabel,
              ))
                OutlinedButton.icon(
                  onPressed: () => unawaited(_import(importVault)),
                  icon: const Icon(PlumoIcons.sync),
                  label: Text(importLabel),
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
    required this.onSearch,
  });

  final FolderTreeController tree;
  final String vaultName;
  final VoidCallback onNewNote;
  final VoidCallback onNewFolder;
  final VoidCallback onSearch;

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
                tooltip:
                    'Search notes '
                    '(${shortcutLabel(WorkspaceKeys.search)})',
                onPressed: onSearch,
                icon: const Icon(PlumoIcons.search),
              ),
              const Spacer(),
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
    required this.importLabel,
    required this.onImport,
    required this.onRemove,
    required this.onHideSidebar,
  });

  final VaultSummary? current;
  final List<VaultSummary> vaults;
  final bool canOpenFolder;
  final ValueChanged<VaultSummary> onOpen;
  final VoidCallback onNewVault;
  final VoidCallback onOpenFolder;

  /// Gets a remote vault as a new vault here (F4); null without a provider.
  final String? importLabel;
  final VoidCallback? onImport;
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
                  if (onImport != null)
                    MenuItemButton(
                      leadingIcon: const Icon(PlumoIcons.sync),
                      onPressed: onImport,
                      child: Text('${importLabel!}…'),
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
  const _ResizeHandle({required this.label, required this.onResize});

  /// What screen readers call the handle.
  final String label;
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
      label: widget.label,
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
