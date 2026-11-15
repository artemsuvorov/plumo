import 'package:material_ui/material_ui.dart';

import '../domain/vault_path.dart';
import '../domain/vault_storage.dart';
import 'vault_browser_view_model.dart';

/// Read-only view of one vault folder: its subfolders and Markdown notes.
/// Opening and editing notes arrives in M2.
class VaultBrowserPage extends StatefulWidget {
  const VaultBrowserPage({
    super.key,
    required this.title,
    required this.storage,
    required this.directory,
  });

  final String title;
  final VaultStorage storage;
  final VaultPath directory;

  @override
  State<VaultBrowserPage> createState() => _VaultBrowserPageState();
}

class _VaultBrowserPageState extends State<VaultBrowserPage> {
  late final VaultBrowserViewModel _viewModel = VaultBrowserViewModel(
    widget.storage,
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

  void _openFolder(VaultEntry folder) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => VaultBrowserPage(
          title: folder.path.name,
          storage: widget.storage,
          directory: folder.path,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: <Widget>[
          IconButton(
            tooltip: 'Refresh',
            onPressed: _viewModel.load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _viewModel,
        builder: (BuildContext context, Widget? _) {
          return switch (_viewModel.state) {
            VaultBrowserLoading() => const Center(
              child: CircularProgressIndicator(),
            ),
            VaultBrowserFailed(:final String message) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(message, textAlign: TextAlign.center),
              ),
            ),
            VaultBrowserLoaded(:final List<VaultEntry> entries)
                when entries.isEmpty =>
              const Center(child: Text('No notes or folders here yet')),
            VaultBrowserLoaded(:final List<VaultEntry> entries) =>
              ListView.builder(
                itemCount: entries.length,
                itemBuilder: (BuildContext context, int index) {
                  final VaultEntry entry = entries[index];
                  return ListTile(
                    leading: Icon(
                      entry.isDirectory
                          ? Icons.folder_outlined
                          : Icons.description_outlined,
                    ),
                    title: Text(entry.path.name),
                    onTap: entry.isDirectory ? () => _openFolder(entry) : null,
                  );
                },
              ),
          };
        },
      ),
    );
  }
}
