import 'package:material_ui/material_ui.dart';

import '../../notes/application/note_service.dart';

/// Asks before [label] is permanently deleted, saying what goes with it.
/// Deleting cannot be undone, so this is one of the few dialogs the app
/// shows. Completes with true when the user confirmed.
Future<bool> confirmDeletion(
  BuildContext context, {
  required String label,
  required DeletionImpact impact,
}) async {
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: Text('Delete "$label"?'),
      content: Text(deletionWarning(impact)),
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
  return confirmed ?? false;
}

/// What deleting an entry destroys, in a sentence or three.
String deletionWarning(DeletionImpact impact) {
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
