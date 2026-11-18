import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../markdown/domain/wiki_link.dart';
import '../../notes/application/note_service.dart';
import '../../notes/domain/entry_name.dart';
import '../../search/application/note_catalog.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/link_resolution.dart';

/// Opens [note], scrolled to the heading [heading] (an anchor as written in
/// a link) when there is one.
typedef NoteOpener = void Function(VaultPath note, {String? heading});

/// The vault's notes as a resolver, listed from the files. Until the index
/// arrives (M4 slice 3) this walks the folders each time.
Future<NoteLinkResolver> loadLinkResolver(VaultStorage storage) async =>
    NoteLinkResolver(await listNotes(storage));

/// Follows a wiki link the user activated in the note [from] (ADR-011).
/// Never throws; problems are explained in a message.
///
/// - One note: [open] opens it, at the link's heading if it has one.
/// - Several notes: a menu at [position] lists them and the user chooses;
///   the app never picks one.
/// - No note: a menu offers Create note, at the place ADR-011 gives
///   (beside [from], or the path the link names). Nothing is created
///   unless the user chooses it. [onCreated] hears about a new note.
/// - A target that can never be a note: a message says why.
Future<void> followWikiLink(
  BuildContext context,
  WikiLinkParts link, {
  required Offset position,
  required VaultPath from,
  required NoteService notes,
  required NoteOpener open,
  VoidCallback? onCreated,
}) async {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  void explain(String message) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  final NoteLinkResolver resolver;
  try {
    resolver = await loadLinkResolver(notes.storage);
  } on StorageFailure catch (error) {
    explain(error.message);
    return;
  }
  if (!context.mounted) {
    return;
  }
  final String name = link.target.isEmpty ? link.text : link.target;
  switch (resolver.resolve(link.target, from: from)) {
    case ResolvedLink(:final VaultPath note):
      open(note, heading: link.heading);
    case AmbiguousLink(:final List<VaultPath> candidates):
      await showContextMenu(
        context,
        position: position,
        title: 'Several notes are called "$name"',
        entries: <ContextMenuEntry>[
          for (final VaultPath candidate in candidates)
            ContextMenuAction(
              label: _place(candidate),
              icon: PlumoIcons.note,
              onSelected: () => open(candidate, heading: link.heading),
            ),
        ],
      );
    case UnresolvedLink(
      :final VaultPath? createAt,
      :final String? cannotCreate,
    ):
      if (createAt == null) {
        explain('There is no note called "$name". $cannotCreate');
        return;
      }
      await showContextMenu(
        context,
        position: position,
        title: 'There is no note called "$name" yet',
        entries: <ContextMenuEntry>[
          ContextMenuAction(
            label:
                'Create note "${noteTitleOf(createAt)}" in '
                '${createAt.parent.isRoot ? 'the vault' : createAt.parent}',
            icon: PlumoIcons.newNote,
            onSelected: () => unawaited(() async {
              try {
                final VaultPath created = await notes.createNoteAt(createAt);
                onCreated?.call();
                open(created);
              } on NoteActionRejected catch (error) {
                explain(error.message);
              } on StorageFailure catch (error) {
                explain(error.message);
              }
            }()),
          ),
        ],
      );
    case InvalidLink(:final String reason):
      explain(reason);
  }
}

/// A note as a menu row shows it: its folder and title.
String _place(VaultPath note) => note.parent.isRoot
    ? noteTitleOf(note)
    : '${note.parent}/${noteTitleOf(note)}';
