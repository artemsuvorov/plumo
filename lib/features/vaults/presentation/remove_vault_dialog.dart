import 'package:material_ui/material_ui.dart';

/// Confirms removing a vault from Plumo's list (owner, 2026-11-30):
/// removing never deletes files, and the dialog says so and how the vault
/// comes back, in both layouts. Pops true to remove.
Future<bool> confirmRemoveVault(BuildContext context, String name) async =>
    await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        // Scrolls on a small screen with the keyboard open (CI, 2026-11-30).
        scrollable: true,
        title: Semantics(
          header: true,
          child: Text('Remove "$name" from the list?'),
        ),
        content: const Text(
          'Nothing is deleted: the folder and its notes stay on this device, '
          'and a synced copy stays where it is synced. Plumo stops showing '
          'and syncing the vault here.\n\n'
          'To bring it back, get it again from its synced copy (Plumo '
          'notices the folder and reopens it as it is), or open the folder.',
        ),
        actions: <Widget>[
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove from list'),
          ),
        ],
      ),
    ) ??
    false;
