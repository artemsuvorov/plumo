import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../notes/application/note_service.dart';
import '../application/vault_service.dart';
import '../domain/vault.dart';
import '../domain/vault_path.dart';
import 'vault_browser_page.dart';
import 'vault_list_view_model.dart';
import '../../sync/application/conflict_state.dart';
import '../../sync/presentation/sync_panel.dart';
import '../../sync/presentation/vault_marks.dart';

/// Asks the user for an existing folder. Returns null when cancelled.
typedef DirectoryPicker = Future<String?> Function();

/// The vault most recently opened that can be opened now, if any.
VaultSummary? lastOpenedVault(List<VaultSummary> vaults) {
  for (final VaultSummary summary in vaults) {
    if (summary.vault.lastOpened != null && summary.available) {
      return summary;
    }
  }
  return null;
}

/// The registered vaults, plus creating and adding vaults. On Android it is
/// the screen under the vault browser: with [openLastVault] the app goes
/// straight into the vault used last, and Back or the vault name in the
/// browser returns here.
class VaultListPage extends StatefulWidget {
  const VaultListPage({
    super.key,
    required this.viewModel,
    this.pickDirectory,
    this.storageNotice,
    this.openLastVault = false,
  });

  final VaultListViewModel viewModel;

  /// Offered as "Open folder" when set (Windows only in the MVP).
  final DirectoryPicker? pickDirectory;

  /// A warning about where notes are stored, shown above the list.
  final String? storageNotice;

  /// Open the most recently used vault as soon as the list is loaded.
  final bool openLastVault;

  @override
  State<VaultListPage> createState() => _VaultListPageState();
}

class _VaultListPageState extends State<VaultListPage> {
  /// Whether the name field for a new vault is shown.
  bool _creating = false;
  bool _reopenPending = false;

  VaultListViewModel get _viewModel => widget.viewModel;

  @override
  void initState() {
    super.initState();
    _reopenPending = widget.openLastVault;
    _viewModel.addListener(_reopenLastVault);
    _reopenLastVault();
    _openRequests = _viewModel.openRequests.listen(_openRequested);
  }

  late final StreamSubscription<VaultId> _openRequests;

  /// Shows a vault something asked for: back to this list, then into it.
  void _openRequested(VaultId id) {
    if (!mounted) {
      return;
    }
    Navigator.of(context).popUntil((Route<Object?> r) => r.isFirst);
    if (_viewModel.state case VaultListLoaded(
      :final List<VaultSummary> vaults,
    )) {
      final VaultSummary? summary = vaults
          .where((VaultSummary s) => s.vault.id == id)
          .firstOrNull;
      if (summary != null) {
        unawaited(_open(summary));
      }
    }
  }

  @override
  void dispose() {
    _viewModel.removeListener(_reopenLastVault);
    unawaited(_openRequests.cancel());
    super.dispose();
  }

  /// Once, when the list first arrives: go into the vault used last.
  void _reopenLastVault() {
    final VaultListState state = _viewModel.state;
    if (!_reopenPending || state is VaultListLoading) {
      return;
    }
    _reopenPending = false;
    final VaultSummary? last = state is VaultListLoaded
        ? lastOpenedVault(state.vaults)
        : null;
    if (last != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_open(last));
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _viewModel,
      builder: (BuildContext context, Widget? _) {
        final bool loaded = _viewModel.state is VaultListLoaded;
        final DirectoryPicker? picker = widget.pickDirectory;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Vaults'),
            actions: <Widget>[
              if (loaded && picker != null)
                IconButton(
                  tooltip: 'Open folder',
                  onPressed: () => _addFolder(picker),
                  icon: const Icon(PlumoIcons.folderOpen),
                ),
            ],
          ),
          body: switch (_viewModel.state) {
            VaultListLoading() => const Center(
              child: CircularProgressIndicator(),
            ),
            VaultListFailed(:final String message) => _Message(
              icon: PlumoIcons.error,
              text: message,
            ),
            VaultListLoaded(:final List<VaultSummary> vaults) => _buildList(
              vaults,
            ),
          },
          floatingActionButton: loaded
              ? FloatingActionButton(
                  // No hero: the vault list's and the browser's buttons
                  // would otherwise fly between the pages, and a tap during
                  // the flight does nothing.
                  heroTag: null,
                  tooltip: 'New vault',
                  onPressed: () => setState(() => _creating = true),
                  child: const Icon(PlumoIcons.add),
                )
              : null,
        );
      },
    );
  }

  Widget _buildList(List<VaultSummary> vaults) {
    final String? notice = widget.storageNotice;
    final PlumoDensity density = PlumoDensity.of(context);
    final SyncScope? sync = SyncScope.scopeOf(context);
    final Future<Vault?> Function(BuildContext)? importVault =
        sync?.importVault;
    return ListView(
      padding: const EdgeInsets.only(bottom: floatingActionClearance),
      children: <Widget>[
        if (notice != null)
          NoticeBar(tone: NoticeTone.warning, message: notice),
        if (vaults.isEmpty && !_creating)
          Padding(
            padding: const EdgeInsets.all(Space.xxl),
            child: Column(
              children: <Widget>[
                const Text('No vaults yet'),
                // An empty installation can get its vault at once (F4).
                if (importVault != null) ...<Widget>[
                  const SizedBox(height: Space.m),
                  FilledButton.icon(
                    onPressed: () => unawaited(_import(importVault)),
                    icon: const Icon(PlumoIcons.sync),
                    label: Text(sync!.importLabel),
                  ),
                  const SizedBox(height: Space.xs),
                  const Text('or create a new vault with +'),
                ],
              ],
            ),
          )
        else
          const SectionLabel('Vaults'),
        if (_creating)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: density.rowPadding,
              vertical: Space.xs,
            ),
            child: InlineNameField(
              initialValue: '',
              hintText: 'Name of the new vault',
              semanticLabel: 'New vault name',
              onSubmit: _create,
              onDone: () => setState(() => _creating = false),
            ),
          ),
        for (final VaultSummary summary in vaults)
          _VaultTile(
            summary: summary,
            onOpen: () => _open(summary),
            onRemove: () => _confirmRemove(summary.vault),
          ),
        if (importVault != null && vaults.isNotEmpty)
          ListTile(
            leading: const Icon(PlumoIcons.sync),
            title: Text(sync!.importLabel),
            onTap: () => unawaited(_import(importVault)),
          ),
      ],
    );
  }

  /// Gets a remote vault as a new vault here, then opens it (F4).
  Future<void> _import(
    Future<Vault?> Function(BuildContext) importVault,
  ) async {
    final Vault? vault = await importVault(context);
    if (vault == null || !mounted) {
      return;
    }
    if (_viewModel.state case VaultListLoaded(
      :final List<VaultSummary> vaults,
    )) {
      final VaultSummary? summary = vaults
          .where((VaultSummary s) => s.vault.id == vault.id)
          .firstOrNull;
      if (summary != null) {
        await _open(summary);
      }
    }
  }

  Future<String?> _create(String name) async {
    final VaultActionResult<Vault> created = await _viewModel.createVault(name);
    switch (created) {
      case VaultActionFailed<Vault>(:final String message):
        return message;
      case VaultActionDone<Vault>(:final Vault value):
        if (mounted) {
          offerSyncForNewVault(context, value);
        }
        return null;
    }
  }

  Future<void> _addFolder(DirectoryPicker picker) async {
    final String? path = await picker();
    if (path == null || !mounted) {
      return;
    }
    _report(await _viewModel.addExistingFolder(path));
  }

  Future<void> _open(VaultSummary summary) async {
    if (!summary.available) {
      _showMessage(
        'The folder of "${summary.vault.name}" is missing or cannot be read: '
        '${summary.locationLabel}',
      );
      return;
    }
    final VaultActionResult<NoteService> result = await _viewModel.openVault(
      summary.vault.id,
    );
    if (!mounted) {
      return;
    }
    switch (result) {
      case VaultActionDone<NoteService>(:final NoteService value):
        // Conflict and "not synced" marks of the open vault (M6).
        VaultMarks.maybeOf(context)?.show(
          load: () => readConflictState(value.storage),
          sync: SyncScope.maybeOf(context)?.of(summary.vault.id),
        );
        final NavigatorState navigator = Navigator.of(context);
        final Route<void> listRoute = ModalRoute.of(context)! as Route<void>;
        await navigator.push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => VaultBrowserPage(
              title: summary.vault.name,
              notes: value,
              directory: VaultPath.root,
              vault: summary.vault.id,
              onSwitchVault: () =>
                  navigator.popUntil((Route<dynamic> r) => r == listRoute),
            ),
          ),
        );
        // The vault just used moves to the top.
        await _viewModel.load();
      case VaultActionFailed<NoteService>(:final String message):
        _showMessage(message);
    }
  }

  /// Removing from the list is confirmed: on Android a vault removed from
  /// the list cannot be added back, because there is no folder picker.
  Future<void> _confirmRemove(Vault vault) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text('Remove "${vault.name}" from the list?'),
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
    if (confirmed != true || !mounted) {
      return;
    }
    _report(await _viewModel.removeVault(vault.id));
  }

  void _report(VaultActionResult<Object?> result) {
    if (result is VaultActionFailed<Object?> && mounted) {
      _showMessage(result.message);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

class _VaultTile extends StatelessWidget {
  const _VaultTile({
    required this.summary,
    required this.onOpen,
    required this.onRemove,
  });

  final VaultSummary summary;
  final VoidCallback onOpen;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(
        summary.available ? PlumoIcons.vault : PlumoIcons.vaultMissing,
        color: summary.available ? null : PlumoColors.of(context).warning,
      ),
      title: Text(summary.vault.name),
      subtitle: Text(
        summary.available
            ? summary.locationLabel
            : 'Folder not found: ${summary.locationLabel}',
      ),
      onTap: onOpen,
      onLongPress: () => openContextMenu(
        context,
        position: Offset.zero,
        entries: _actions(),
        title: summary.vault.name,
      ),
      trailing: ContextMenuButton(
        tooltip: 'Actions for ${summary.vault.name}',
        title: summary.vault.name,
        entries: _actions,
      ),
    );
  }

  /// The same actions behind the "more" button and a long press.
  List<ContextMenuEntry> _actions() => <ContextMenuEntry>[
    ContextMenuAction(
      label: 'Remove from list',
      icon: PlumoIcons.removeFromList,
      onSelected: onRemove,
    ),
  ];
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: Space.xxl),
            const SizedBox(height: Space.m),
            Text(text, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}
