import 'package:material_ui/material_ui.dart';

import '../../markdown/domain/wiki_link.dart';
import '../../search/application/note_catalog.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/link_resolution.dart';

/// Follows a wiki link the user activated in the note [from]: opens the one
/// note it resolves to through [open], and otherwise says why it cannot
/// (ADR-011). Never throws.
///
/// An ambiguous link never opens one of its candidates: the user must
/// choose, which the picker of the next slice offers. Until the index
/// arrives (M4 slice 3) the vault's notes are listed from the files.
Future<void> followWikiLink(
  BuildContext context,
  WikiLinkParts link, {
  required VaultPath from,
  required VaultStorage storage,
  required ValueChanged<VaultPath>? open,
}) async {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  void explain(String message) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  final List<VaultPath> notes;
  try {
    notes = await listNotes(storage);
  } on StorageFailure catch (error) {
    explain(error.message);
    return;
  }
  final String name = link.target.isEmpty ? link.text : link.target;
  switch (NoteLinkResolver(notes).resolve(link.target, from: from)) {
    case ResolvedLink(:final VaultPath note):
      if (open == null) {
        explain('Links to other notes cannot be opened here.');
      } else if (note != from) {
        open(note);
      }
    case AmbiguousLink(:final List<VaultPath> candidates):
      explain(
        'Several notes are called "$name": '
        '${candidates.map((VaultPath c) => c.toString()).join(', ')}.',
      );
    case UnresolvedLink(:final String? cannotCreate):
      explain(
        cannotCreate == null
            ? 'There is no note called "$name" yet.'
            : 'There is no note called "$name". $cannotCreate',
      );
    case InvalidLink(:final String reason):
      explain(reason);
  }
}
