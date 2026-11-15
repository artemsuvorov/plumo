import 'package:material_ui/material_ui.dart';

import '../domain/vault_path.dart';
import 'vault_list_view_model.dart';

/// Lists the folders directly inside a folder, for [showFolderPicker].
typedef SubfolderLister = Future<VaultActionResult<List<VaultPath>>> Function(
  VaultPath folder,
);

/// Lets the user walk the vault's folders and choose one. Returns the chosen
/// folder, or null when cancelled.
///
/// [exclude] is not offered: a folder cannot be moved into itself.
Future<VaultPath?> showFolderPicker(
  BuildContext context, {
  required String title,
  required VaultPath start,
  required SubfolderLister listSubfolders,
  VaultPath? exclude,
}) {
  return showDialog<VaultPath>(
    context: context,
    builder: (BuildContext context) => _FolderPickerDialog(
      title: title,
      start: start,
      listSubfolders: listSubfolders,
      exclude: exclude,
    ),
  );
}

class _FolderPickerDialog extends StatefulWidget {
  const _FolderPickerDialog({
    required this.title,
    required this.start,
    required this.listSubfolders,
    required this.exclude,
  });

  final String title;
  final VaultPath start;
  final SubfolderLister listSubfolders;
  final VaultPath? exclude;

  @override
  State<_FolderPickerDialog> createState() => _FolderPickerDialogState();
}

class _FolderPickerDialogState extends State<_FolderPickerDialog> {
  late VaultPath _folder = widget.start;
  List<VaultPath>? _subfolders;
  String? _error;

  @override
  void initState() {
    super.initState();
    _show(widget.start);
  }

  Future<void> _show(VaultPath folder) async {
    setState(() {
      _folder = folder;
      _subfolders = null;
      _error = null;
    });
    final VaultActionResult<List<VaultPath>> listed = await widget
        .listSubfolders(folder);
    if (!mounted || _folder != folder) {
      return;
    }
    setState(() {
      switch (listed) {
        case VaultActionDone<List<VaultPath>>(:final List<VaultPath> value):
          _subfolders = <VaultPath>[
            for (final VaultPath path in value)
              if (path != widget.exclude) path,
          ];
        case VaultActionFailed<List<VaultPath>>(:final String message):
          _error = message;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<VaultPath>? subfolders = _subfolders;
    final String? error = _error;
    return AlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.symmetric(vertical: 12),
      content: SizedBox(
        width: 360,
        height: 320,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                _folder.isRoot ? 'In: vault root' : 'In: $_folder',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: error != null
                  ? Center(child: Text(error, textAlign: TextAlign.center))
                  : subfolders == null
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      children: <Widget>[
                        if (!_folder.isRoot)
                          ListTile(
                            leading: const Icon(Icons.arrow_upward),
                            title: const Text('Up one level'),
                            onTap: () => _show(_folder.parent),
                          ),
                        for (final VaultPath folder in subfolders)
                          ListTile(
                            leading: const Icon(Icons.folder_outlined),
                            title: Text(folder.name),
                            onTap: () => _show(folder),
                          ),
                        if (subfolders.isEmpty)
                          const ListTile(
                            title: Text('No folders here'),
                            enabled: false,
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: error == null && subfolders != null
              ? () => Navigator.of(context).pop(_folder)
              : null,
          child: const Text('Move here'),
        ),
      ],
    );
  }
}
