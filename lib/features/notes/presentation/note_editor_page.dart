import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../index/application/vault_index.dart';
import '../../markdown/application/markdown_parser.dart';
import '../../markdown/domain/tag_name.dart';
import '../../search/presentation/search_page.dart';
import '../../vaults/domain/vault_path.dart';
import '../application/note_service.dart';
import 'note_pane.dart';

export '../domain/editor_mode.dart';

/// A note on a screen of its own, left with Back (Android, and narrow
/// layouts). The editing itself is [NotePane].
///
/// Leaving saves the note first. If it cannot be saved, the user decides
/// between staying and discarding the edits.
class NoteEditorPage extends StatefulWidget {
  const NoteEditorPage({
    super.key,
    required this.notes,
    required this.path,
    this.parser = const MarkdownParser(),
    this.initialMode,
    this.initialHeading,
  });

  final NoteService notes;
  final VaultPath path;

  /// Parses the note for Reading mode.
  final MarkdownParser parser;

  /// The mode a note opens in.
  final EditorMode? initialMode;

  /// A heading to show once the note is open (a link's `#Heading`).
  final String? initialHeading;

  @override
  State<NoteEditorPage> createState() => _NoteEditorPageState();
}

class _NoteEditorPageState extends State<NoteEditorPage> {
  final GlobalKey<NotePaneState> _pane = GlobalKey<NotePaneState>();
  bool _leaving = false;

  void _close() {
    if (_leaving) {
      return;
    }
    _leaving = true;
    Navigator.of(context).pop();
  }

  Future<void> _leave() async {
    final bool canLeave = await _pane.currentState?.prepareToLeave() ?? true;
    if (canLeave && mounted) {
      _close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, void _) {
        if (!didPop && !_leaving) {
          unawaited(_leave());
        }
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          child: NotePane(
            key: _pane,
            notes: widget.notes,
            path: widget.path,
            parser: widget.parser,
            initialMode: widget.initialMode,
            initialHeading: widget.initialHeading,
            primary: true,
            showLinkOffers: true,
            leading: const BackButton(),
            onGone: _close,
            // A linked note opens as a new screen; Back returns here.
            onOpenNote: (VaultPath note, {String? heading}) => unawaited(
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => NoteEditorPage(
                    notes: widget.notes,
                    path: note,
                    parser: widget.parser,
                    initialHeading: heading,
                  ),
                ),
              ),
            ),
            // A tapped tag opens search for it; a note found opens on top.
            onOpenTag: (Tag tag) => unawaited(
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => SearchPage(
                    index: switch (widget.notes.catalog) {
                      final VaultIndex index => index,
                      _ => null,
                    },
                    initialQuery: '#${tag.name}',
                    onOpen: (VaultPath note) => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext context) => NoteEditorPage(
                          notes: widget.notes,
                          path: note,
                          parser: widget.parser,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
