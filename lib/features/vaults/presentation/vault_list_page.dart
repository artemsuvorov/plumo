import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../notes/application/note_service.dart';
import '../application/vault_service.dart';
import '../domain/vault.dart';
import '../domain/vault_path.dart';
import 'vault_browser_page.dart';
import 'vault_list_view_model.dart';

/// Asks the user for an existing folder. Returns null when cancelled.
typedef DirectoryPicker = Future<String?> Function();

/// Home screen: the registered vaults, plus creating and adding vaults.
class VaultListPage extends StatelessWidget {
  const VaultListPage({
    super.key,
    required this.viewModel,
    this.pickDirectory,
    this.storageNotice,
  });

  final VaultListViewModel viewModel;

  /// Offered as "Open folder" when set (Windows only in the MVP).
  final DirectoryPicker? pickDirectory;

  /// A warning about where notes are stored, shown above the list.
  final String? storageNotice;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (BuildContext context, Widget? _) {
        return Scaffold(
          appBar: AppBar(title: const Text('Vaults')),
          body: switch (viewModel.state) {
            VaultListLoading() => const Center(
              child: CircularProgressIndicator(),
            ),
            VaultListFailed(:final String message) => _Message(
              icon: PlumoIcons.error,
              text: message,
            ),
            VaultListLoaded(:final List<VaultSummary> vaults) => _buildList(
              context,
              vaults,
            ),
          },
          floatingActionButton: viewModel.state is VaultListLoaded
              ? _buildActions(context)
              : null,
        );
      },
    );
  }

  Widget _buildList(BuildContext context, List<VaultSummary> vaults) {
    final String? notice = storageNotice;
    return ListView(
      padding: EdgeInsets.only(
        bottom: floatingActionsClearance(
          context,
          buttons: pickDirectory == null ? 1 : 2,
        ),
      ),
      children: <Widget>[
        if (notice != null)
          NoticeBar(tone: NoticeTone.warning, message: notice),
        if (vaults.isEmpty)
          const Padding(
            padding: EdgeInsets.all(Space.xxl),
            child: Center(child: Text('No vaults yet')),
          )
        else
          const SectionLabel('Vaults'),
        for (final VaultSummary summary in vaults)
          _VaultTile(
            summary: summary,
            onOpen: () => _open(context, summary),
            onRemove: () => _confirmRemove(context, summary.vault),
          ),
      ],
    );
  }

  Widget _buildActions(BuildContext context) {
    final DirectoryPicker? picker = pickDirectory;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: <Widget>[
        if (picker != null) ...<Widget>[
          FloatingActionButton.extended(
            heroTag: 'open-folder',
            onPressed: () => _addFolder(context, picker),
            icon: const Icon(PlumoIcons.folderOpen),
            label: const Text('Open folder'),
          ),
          const SizedBox(height: Space.m),
        ],
        FloatingActionButton.extended(
          heroTag: 'new-vault',
          onPressed: () => _create(context),
          icon: const Icon(PlumoIcons.add),
          label: const Text('New vault'),
        ),
      ],
    );
  }

  Future<void> _create(BuildContext context) async {
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const _NewVaultDialog(),
    );
    if (name == null || !context.mounted) {
      return;
    }
    final VaultActionResult<Object?> created = await viewModel.createVault(
      name,
    );
    if (context.mounted) {
      _report(context, created);
    }
  }

  Future<void> _addFolder(BuildContext context, DirectoryPicker picker) async {
    final String? path = await picker();
    if (path == null || !context.mounted) {
      return;
    }
    final VaultActionResult<Object?> added = await viewModel.addExistingFolder(
      path,
    );
    if (context.mounted) {
      _report(context, added);
    }
  }

  Future<void> _open(BuildContext context, VaultSummary summary) async {
    if (!summary.available) {
      _showMessage(
        context,
        'The folder of "${summary.vault.name}" is missing or cannot be read: '
        '${summary.locationLabel}',
      );
      return;
    }
    final VaultActionResult<NoteService> result = await viewModel.openVault(
      summary.vault.id,
    );
    if (!context.mounted) {
      return;
    }
    switch (result) {
      case VaultActionDone<NoteService>(:final NoteService value):
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => VaultBrowserPage(
              title: summary.vault.name,
              notes: value,
              directory: VaultPath.root,
            ),
          ),
        );
        // The vault just used moves to the top.
        await viewModel.load();
      case VaultActionFailed<NoteService>(:final String message):
        _showMessage(context, message);
    }
  }

  Future<void> _confirmRemove(BuildContext context, Vault vault) async {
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
    if (confirmed != true || !context.mounted) {
      return;
    }
    final VaultActionResult<Object?> removed = await viewModel.removeVault(
      vault.id,
    );
    if (context.mounted) {
      _report(context, removed);
    }
  }

  void _report(BuildContext context, VaultActionResult<Object?> result) {
    if (result is VaultActionFailed<Object?>) {
      _showMessage(context, result.message);
    }
  }

  void _showMessage(BuildContext context, String message) {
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
      trailing: PopupMenuButton<void>(
        tooltip: 'Vault actions',
        icon: const Icon(PlumoIcons.more),
        itemBuilder: (BuildContext context) => <PopupMenuEntry<void>>[
          PopupMenuItem<void>(
            onTap: onRemove,
            child: const Text('Remove from list'),
          ),
        ],
      ),
    );
  }
}

class _NewVaultDialog extends StatefulWidget {
  const _NewVaultDialog();

  @override
  State<_NewVaultDialog> createState() => _NewVaultDialogState();
}

class _NewVaultDialogState extends State<_NewVaultDialog> {
  final TextEditingController _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_name.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New vault'),
      content: TextField(
        controller: _name,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Name'),
        onSubmitted: (_) => _submit(),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(onPressed: _submit, child: const Text('Create')),
      ],
    );
  }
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
