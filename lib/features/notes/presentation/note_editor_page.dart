import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../application/note_document.dart';
import '../application/note_service.dart';
import '../domain/entry_name.dart';

/// Edits one note as raw Markdown source, with autosave and a save
/// indicator.
///
/// Autosave does the saving. In addition the note is flushed when the page
/// is left, when the app is paused, hidden, or asked to exit, and on Ctrl+S;
/// those flushes are best-effort.
class NoteEditorPage extends StatefulWidget {
  const NoteEditorPage({super.key, required this.notes, required this.path});

  final NoteService notes;
  final VaultPath path;

  @override
  State<NoteEditorPage> createState() => _NoteEditorPageState();
}

class _NoteEditorPageState extends State<NoteEditorPage> {
  final TextEditingController _controller = TextEditingController();
  late final AppLifecycleListener _lifecycle;

  NoteDocument? _document;
  StreamSubscription<void>? _documentChanges;
  String? _loadError;
  bool _leaving = false;
  bool _discardOnClose = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: _flushBestEffort,
      onHide: _flushBestEffort,
      onPause: _flushBestEffort,
      onResume: () => unawaited(_document?.checkDisk()),
      onExitRequested: () async {
        await _document?.flush();
        return AppExitResponse.exit;
      },
    );
    unawaited(_open());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_documentChanges?.cancel());
    final NoteDocument? document = _document;
    if (document != null) {
      unawaited(widget.notes.close(document, discard: _discardOnClose));
    }
    _controller.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final NoteDocument document;
    try {
      document = await widget.notes.open(widget.path);
    } on StorageFailure catch (failure) {
      if (mounted) {
        setState(() => _loadError = failure.message);
      }
      return;
    }
    if (!mounted) {
      unawaited(widget.notes.close(document));
      return;
    }
    _controller.text = document.text;
    _documentChanges = document.changes.listen((_) => _onDocumentChanged());
    setState(() => _document = document);
  }

  void _onDocumentChanged() {
    final NoteDocument document = _document!;
    if (!mounted) {
      return;
    }
    if (document.state == SaveState.gone) {
      _close();
      return;
    }
    if (_controller.text != document.text) {
      // The text was replaced from disk; keep the cursor where it fits.
      final int offset = _controller.selection.baseOffset.clamp(
        0,
        document.text.length,
      );
      _controller.value = TextEditingValue(
        text: document.text,
        selection: TextSelection.collapsed(offset: offset),
      );
    }
    setState(() {});
  }

  void _flushBestEffort() => unawaited(_document?.flush());

  void _close() {
    if (_leaving) {
      return;
    }
    _leaving = true;
    Navigator.of(context).pop();
  }

  /// Leaves the editor once the note is saved. If it cannot be saved, the
  /// user decides between staying and discarding the edits.
  Future<void> _leave() async {
    final NoteDocument? document = _document;
    if (document == null) {
      _close();
      return;
    }
    final bool saved = await document.flush();
    if (!mounted || _leaving) {
      return;
    }
    if (saved || document.state == SaveState.gone) {
      _close();
      return;
    }
    final bool? discard = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Your changes are not saved'),
        content: Text(
          document.state == SaveState.changedOnDisk
              ? 'This note was changed outside Plumo. Leaving now discards '
                    'your edits.'
              : 'The note could not be saved '
                    '(${document.failureMessage ?? 'unknown error'}). '
                    'Leaving now discards your edits.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Stay'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Discard changes'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      _discardOnClose = true;
      _close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final NoteDocument? document = _document;
    final String? loadError = _loadError;
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, void _) {
        if (!didPop) {
          unawaited(_leave());
        }
      },
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.keyS, control: true):
              _flushBestEffort,
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(noteTitleOf(document?.path ?? widget.path)),
            actions: <Widget>[
              if (document != null) _SaveIndicator(state: document.state),
            ],
          ),
          body: switch ((document, loadError)) {
            (_, final String message?) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(message, textAlign: TextAlign.center),
              ),
            ),
            (null, _) => const Center(child: CircularProgressIndicator()),
            (final NoteDocument document, _) => Column(
              children: <Widget>[
                _Notice(document: document),
                Expanded(
                  child: TextField(
                    controller: _controller,
                    onChanged: document.edit,
                    autofocus: document.text.isEmpty,
                    expands: true,
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    textAlignVertical: TextAlignVertical.top,
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.all(16),
                      hintText: 'Start writing',
                    ),
                  ),
                ),
              ],
            ),
          },
        ),
      ),
    );
  }
}

/// Save state as an icon plus words, so it does not depend on color.
class _SaveIndicator extends StatelessWidget {
  const _SaveIndicator({required this.state});

  final SaveState state;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, String label)? shown = switch (state) {
      SaveState.clean || SaveState.gone => null,
      SaveState.dirty || SaveState.saving => (Icons.sync, 'Saving…'),
      SaveState.saved => (Icons.check, 'Saved'),
      SaveState.failed => (Icons.error_outline, 'Save failed'),
      SaveState.changedOnDisk => (Icons.warning_amber_outlined, 'Not saved'),
    };
    if (shown == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(shown.$1, size: 18),
          const SizedBox(width: 6),
          Text(shown.$2),
        ],
      ),
    );
  }
}

/// Explains a failed save or an external change and offers the way out.
class _Notice extends StatelessWidget {
  const _Notice({required this.document});

  final NoteDocument document;

  @override
  Widget build(BuildContext context) {
    final String? detail = document.failureMessage;
    final (String text, List<Widget> actions) = switch (document.state) {
      SaveState.failed => (
        'This note could not be saved. ${detail ?? ''}',
        <Widget>[
          TextButton(onPressed: document.flush, child: const Text('Retry')),
        ],
      ),
      SaveState.changedOnDisk => (
        <String>[
          document.diskVersionMissing
              ? 'This note was deleted outside Plumo.'
              : 'This note was changed outside Plumo.',
          'Your edits are not saved.',
          ?detail,
        ].join(' '),
        <Widget>[
          TextButton(
            onPressed: document.keepMine,
            child: const Text('Keep mine'),
          ),
          TextButton(
            onPressed: document.loadFromDisk,
            child: const Text('Load from disk'),
          ),
        ],
      ),
      _ => ('', const <Widget>[]),
    };
    if (actions.isEmpty) {
      return const SizedBox.shrink();
    }
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(text, style: TextStyle(color: colors.onErrorContainer)),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
          ],
        ),
      ),
    );
  }
}
