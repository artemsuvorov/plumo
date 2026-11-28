import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../index/application/vault_index.dart';
import '../../index/domain/backlink.dart';
import '../../links/presentation/link_update_views.dart';
import '../../links/domain/heading_anchor.dart';
import '../../links/domain/link_resolution.dart';
import '../../links/presentation/backlinks_view.dart';
import '../../links/presentation/wiki_link_navigation.dart';
import '../../markdown/application/markdown_formatting.dart';
import '../../markdown/application/markdown_parser.dart';
import '../../markdown/domain/markdown_document.dart';
import '../../markdown/domain/wiki_link.dart';
import '../../markdown/domain/wiki_link_locator.dart';
import '../../markdown/presentation/external_links.dart';
import '../../markdown/presentation/markdown_editing_controller.dart';
import '../../markdown/presentation/markdown_toolbar.dart';
import '../../markdown/presentation/markdown_view.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../application/note_document.dart';
import '../application/note_service.dart';
import '../domain/editor_mode.dart';
import '../domain/entry_name.dart';
import '../domain/text_find.dart';
import 'default_editor_mode.dart';
import '../../links/application/link_completion.dart';
import '../../links/application/link_suggestions.dart';
import '../../search/domain/title_search.dart';
import 'link_suggestion_views.dart';
import 'find_bar.dart';
import '../../sync/presentation/vault_marks.dart';

export '../domain/editor_mode.dart';

/// What a pane tells its host: shown in the note's tab.
@immutable
final class PaneStatus {
  const PaneStatus({
    this.mode = EditorMode.livePreview,
    this.saveState,
    this.hasUnsavedChanges = false,
    this.loaded = false,
  });

  final EditorMode mode;
  final SaveState? saveState;

  /// Edits not on disk yet: typed and not saved, or a save failed.
  final bool hasUnsavedChanges;
  final bool loaded;

  @override
  bool operator ==(Object other) =>
      other is PaneStatus &&
      other.mode == mode &&
      other.saveState == saveState &&
      other.hasUnsavedChanges == hasUnsavedChanges &&
      other.loaded == loaded;

  @override
  int get hashCode => Object.hash(mode, saveState, hasUnsavedChanges, loaded);
}

/// Shows one note in Source, Live Preview, or Reading mode, with autosave,
/// a header with the mode controls, and notices about saving.
///
/// The two editing modes are one text field with two looks; Reading draws
/// the parsed text. Switching never touches the document, so unsaved text,
/// autosave, and external-change notices behave the same in every mode.
///
/// Autosave does the saving. In addition the note is flushed when the pane
/// is closed, when the app is paused, hidden, or asked to exit, and on
/// Ctrl+S; those flushes are best-effort. Whoever closes the pane asks
/// [NotePaneState.prepareToLeave] first, so edits that cannot be saved are
/// never dropped without the user's say.
///
/// The pane is used as a whole screen on Android ([NoteEditorPage]) and as
/// the main area of the workspace on Windows.
class NotePane extends StatefulWidget {
  const NotePane({
    super.key,
    required this.notes,
    required this.path,
    this.parser = const MarkdownParser(),
    this.initialMode,
    this.leading,
    this.primary = false,
    this.onGone,
    this.onPathChanged,
    this.onCloseRequested,
    this.showLinkOffers = false,
    this.onOpenNote,
    this.onOpenTag,
    this.initialHeading,
    this.showHeader = true,
    this.status,
  });

  final NoteService notes;
  final VaultPath path;

  /// Parses the note for Reading mode.
  final MarkdownParser parser;

  /// The mode a note opens in.
  final EditorMode? initialMode;

  /// Shown before the title, such as a back button.
  final Widget? leading;

  /// Whether the header sits at the top of the screen and must leave room
  /// for the system status bar.
  final bool primary;

  /// Called once when the note no longer exists (deleted in the app), so
  /// the owner can close the pane.
  final VoidCallback? onGone;

  /// Called when the note is renamed or moved while it is open, with its
  /// new path, so the owner can follow it.
  final ValueChanged<VaultPath>? onPathChanged;

  /// Offered as a Close button in the header when set (the workspace;
  /// a screen is left with Back instead).
  final VoidCallback? onCloseRequested;

  /// Whether this pane shows the offers to update links after a rename or
  /// move: on a phone's note screen, where the title is renamed. The
  /// workspace shows them once, above its panes.
  final bool showLinkOffers;

  /// Opens another note when a wiki link to it is followed: in the
  /// workspace's active group on Windows, as a new screen on Android.
  /// Without it, links to other notes only explain themselves.
  final NoteOpener? onOpenNote;

  /// Finds the notes with a tag tapped in Reading (ADR-019, section 10).
  /// Without it, tags are not tappable.
  final TagTap? onOpenTag;

  /// A heading anchor (as written in a link) to show once the note is
  /// open, such as when a link with `#Heading` opened it.
  final String? initialHeading;

  /// False when the host shows the note's title and mode controls itself,
  /// as the workspace's tab strip does.
  final bool showHeader;

  /// Receives the pane's mode and save state, for a tab to show.
  final ValueNotifier<PaneStatus>? status;

  @override
  State<NotePane> createState() => NotePaneState();
}

class NotePaneState extends State<NotePane> {
  final MarkdownEditingController _controller = MarkdownEditingController();
  final ScrollController _editorScroll = ScrollController();
  final FocusNode _editorFocus = FocusNode();

  /// The editor's undo history, shared with the toolbar's Undo and Redo.
  final UndoHistoryController _undo = UndoHistoryController();

  /// Holds keyboard focus while reading, so that shortcuts keep working
  /// when the text field does not have it.
  final FocusNode _pageFocus = FocusNode(debugLabel: 'note pane');
  late final AppLifecycleListener _lifecycle;

  /// The mode the note opened in: its own, or the default from settings.
  late final EditorMode _openingMode =
      widget.initialMode ?? DefaultEditorMode.of(context);

  late EditorMode _mode = _openingMode;

  /// The editing mode to return to from Reading.
  late EditorMode _editingMode = _openingMode.isEditing
      ? _openingMode
      : EditorMode.livePreview;

  /// How far the editor was scrolled when Reading was opened, 0 to 1.
  double _readingStartFraction = 0;

  final GlobalKey<_ReadingPaneState> _reading = GlobalKey<_ReadingPaneState>();

  /// A heading to show once the note is loaded and laid out.
  late String? _pendingHeading = widget.initialHeading;

  /// Where the last pointer went down on the editor, for a menu that a
  /// Ctrl+click on a link opens there.
  Offset _lastPointer = Offset.zero;

  // Find in note. It reads the text and moves the selection only when the
  // user goes to a match; it never edits, saves, or touches undo.
  bool _finding = false;
  final TextEditingController _findQuery = TextEditingController();
  final FocusNode _findFocus = FocusNode(debugLabel: 'Find in note');
  List<TextMatch> _found = const <TextMatch>[];
  int _current = -1;
  String _foundIn = '';

  /// The matches in Reading, in reading order, which is where they are in
  /// the formatted text rather than in the source.
  List<_ReadingMatch> _readingFound = const <_ReadingMatch>[];

  NoteDocument? _document;

  /// This pane's hold on the note, released when the pane goes away.
  NoteLease? _lease;
  StreamSubscription<void>? _documentChanges;
  String? _loadError;
  bool _goneReported = false;

  /// The path last reported through [NotePane.onPathChanged].
  late VaultPath _reportedPath = widget.path;

  /// Whether the title is being edited in place to rename the note.
  bool _renaming = false;

  /// Renames the note to [title]. Completes with the reason when refused.
  Future<String?> _renameTo(NoteDocument document, String title) async {
    try {
      await widget.notes.rename(document.path, title);
      return null;
    } on NoteActionRejected catch (error) {
      return error.message;
    } on StorageFailure catch (failure) {
      return failure.message;
    }
  }

  Widget _title(NoteDocument? document) {
    final String title = noteTitleOf(document?.path ?? widget.path);
    if (document == null) {
      return Text(title);
    }
    if (_renaming) {
      return InlineNameField(
        initialValue: title,
        semanticLabel: 'Note title',
        onSubmit: (String name) => _renameTo(document, name),
        onDone: () => setState(() => _renaming = false),
      );
    }
    return Tooltip(
      message: 'Rename note',
      // The whole title area is the target, not only the letters: a short
      // title is otherwise hard to hit.
      child: InkWell(
        onTap: () => setState(() => _renaming = true),
        borderRadius: Radii.controlRadius,
        child: SizedBox(
          width: double.infinity,
          height: PlumoDensity.of(context).controlHeight + Space.s,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.xs),
              child: Text(title, overflow: TextOverflow.ellipsis),
            ),
          ),
        ),
      ),
    );
  }

  bool _discardOnClose = false;

  // [[ suggestions (M4 slice 9). Shown while the caret is in a link
  // target; the list comes from the vault's catalog, which may be behind,
  // and the link written is checked against the files when chosen.
  LinkCompletion? _linkCompletion;
  List<TitleMatch> _suggestions = const <TitleMatch>[];
  int _suggestion = 0;
  List<VaultPath>? _suggestionNotes;
  bool _loadingSuggestionNotes = false;

  /// The target start the user dismissed with Esc; nothing is suggested
  /// there again until the caret leaves that link.
  int? _suggestionsDismissedAt;

  /// Where the desktop list goes, in the editor's coordinates.
  Offset? _suggestionAt;
  final GlobalKey _editorStack = GlobalKey();

  bool get _suggesting => _linkCompletion != null && _suggestions.isNotEmpty;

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
    _controller.styling = _stylingOf(_editingMode);
    _editorScroll.addListener(
      () => _controller.scrolledTo(_scrollFraction(_editorScroll)),
    );
    _controller.addListener(_textMayHaveChanged);
    _controller.addListener(_updateLinkSuggestions);
    _editorFocus.addListener(_updateLinkSuggestions);
    _editorScroll.addListener(_placeSuggestions);
    unawaited(_open());
  }

  static MarkdownStyling _stylingOf(EditorMode mode) =>
      mode == EditorMode.source
      ? MarkdownStyling.source
      : MarkdownStyling.livePreview;

  static double _scrollFraction(ScrollController controller) {
    if (!controller.hasClients) {
      return 0;
    }
    final ScrollPosition position = controller.position;
    return position.maxScrollExtent <= 0
        ? 0
        : (position.pixels / position.maxScrollExtent).clamp(0.0, 1.0);
  }

  /// Changes how the note is shown. The text, its unsaved changes, the
  /// selection, and the undo history are not touched.
  void _setMode(EditorMode mode) {
    if (mode == _mode) {
      return;
    }
    // A current match Reading shows as written stays current in the
    // editor, found at the same place in the source.
    final int? from =
        !_mode.isEditing &&
            mode.isEditing &&
            _current >= 0 &&
            _current < _readingFound.length
        ? _readingFound[_current].source
        : null;
    setState(() {
      if (mode.isEditing) {
        _editingMode = mode;
        _controller.styling = _stylingOf(mode);
      } else {
        _readingStartFraction = _scrollFraction(_editorScroll);
        (_finding ? _findFocus : _pageFocus).requestFocus();
      }
      _mode = mode;
    });
    if (_finding) {
      // Matches are counted in what the mode shows, so they start over.
      _refind(from: from);
    }
    _publish();
  }

  void _toggleReading() =>
      _setMode(_mode.isEditing ? EditorMode.reading : _editingMode);

  /// The mode the note is shown in.
  EditorMode get mode => _mode;

  /// Shows the note in [mode], as the view menu does.
  void setMode(EditorMode mode) => _setMode(mode);

  /// Switches between reading and the last editing mode, as Ctrl+E does.
  void toggleReading() => _toggleReading();

  /// Saves the note now, as Ctrl+S does in the editor.
  void saveNow() => _flushBestEffort();

  /// Tells whoever shows this pane's status (a tab) what changed.
  void _publish() {
    final NoteDocument? document = _document;
    widget.status?.value = PaneStatus(
      mode: _mode,
      saveState: document?.state,
      hasUnsavedChanges: document?.hasUnsavedChanges ?? false,
      loaded: document != null,
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_documentChanges?.cancel());
    // Saved by the service when this was the last holder; kept open by it
    // if the save fails, so the text is not lost.
    unawaited(_lease?.release(discard: _discardOnClose));
    _controller.dispose();
    _findQuery.dispose();
    _findFocus.dispose();
    _editorScroll.dispose();
    _editorFocus.dispose();
    _undo.dispose();
    _pageFocus.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final NoteLease lease;
    try {
      lease = await widget.notes.acquire(widget.path);
    } on StorageFailure catch (failure) {
      if (mounted) {
        setState(() => _loadError = failure.message);
      }
      return;
    }
    if (!mounted) {
      unawaited(lease.release());
      return;
    }
    _lease = lease;
    final NoteDocument document = lease.document;
    _controller.text = document.text;
    _documentChanges = document.changes.listen((_) => _onDocumentChanged());
    setState(() => _document = document);
    _publish();
    _revealPendingHeading();
  }

  // --- Find in note -----------------------------------------------------------

  /// Opens the find bar (Ctrl+F), with the selected text as the query when
  /// a short piece of one line is selected in the editor.
  void openFind() {
    if (_document == null) {
      return;
    }
    final TextSelection selection = _controller.selection;
    if (_mode.isEditing && selection.isValid && !selection.isCollapsed) {
      final String selected = selection.textInside(_controller.text);
      if (selected.length <= 100 && !selected.contains('\n')) {
        _findQuery.text = selected;
      }
    }
    setState(() => _finding = true);
    _findQuery.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _findQuery.text.length,
    );
    _findFocus.requestFocus();
    _refind();
  }

  /// Closes the find bar and gives the keyboard back to the editor, with
  /// the selection where the last move to a match left it.
  void closeFind() {
    if (!_finding) {
      return;
    }
    setState(() {
      _finding = false;
      _found = const <TextMatch>[];
      _readingFound = const <_ReadingMatch>[];
      _current = -1;
    });
    _controller.clearFound();
    if (_mode.isEditing) {
      _editorFocus.requestFocus();
    }
  }

  /// Finds the query again in the current text. The current match becomes
  /// the first one at or after the caret, and is scrolled into view; the
  /// selection does not move until the user goes to a match.
  ///
  /// [from], when given, takes the caret's place.
  void _refind({int? from}) {
    if (!_mode.isEditing) {
      _refindReading(keepCurrent: false);
      return;
    }
    final String text = _controller.text;
    final List<TextMatch> found = findInText(text, _findQuery.text);
    final int caret =
        from ??
        (_controller.selection.isValid ? _controller.selection.start : 0);
    int current = -1;
    if (found.isNotEmpty) {
      current = found.indexWhere((TextMatch m) => m.start >= caret);
      if (current < 0) {
        current = 0;
      }
    }
    setState(() {
      _found = found;
      _current = current;
      _foundIn = text;
    });
    _showFound();
    if (current >= 0) {
      _scrollEditorTo(found[current].start);
    }
  }

  /// Finds the query in the formatted note that Reading shows. The current
  /// match is the first one, or, when the note was formatted again, the
  /// one at the same place in the order; its block is scrolled into view.
  void _refindReading({required bool keepCurrent}) {
    final MarkdownDocument? document = _reading.currentState?.document;
    final String query = _findQuery.text;
    final List<_ReadingMatch> found = <_ReadingMatch>[
      if (document != null)
        for (final ReadingText run in readingTexts(document))
          for (final TextMatch m in findInText(run.text, query))
            (
              block: run.block,
              container: run.container,
              start: m.start,
              end: m.end,
              source: switch (run.sourceStart) {
                final int at => at + m.start,
                null => null,
              },
            ),
    ];
    final int current = found.isEmpty
        ? -1
        : keepCurrent
        ? _current.clamp(0, found.length - 1)
        : 0;
    setState(() {
      _readingFound = found;
      _current = current;
    });
    if (current >= 0 && !keepCurrent) {
      _reading.currentState?.revealBlock(found[current].block);
    }
  }

  /// The ranges to highlight in one run of Reading's text.
  List<FoundRange> _foundRangesIn(Object container) => <FoundRange>[
    for (final (int i, _ReadingMatch m) in _readingFound.indexed)
      if (identical(m.container, container))
        (start: m.start, end: m.end, current: i == _current),
  ];

  /// After an edit while the bar is open: the matches of the new text,
  /// keeping the current position as near as possible.
  void _textMayHaveChanged() {
    // Reading counts again once the new text is formatted (onParsed).
    if (!_finding || !_mode.isEditing || _controller.text == _foundIn) {
      return;
    }
    final List<TextMatch> found = findInText(_controller.text, _findQuery.text);
    setState(() {
      _found = found;
      _current = found.isEmpty ? -1 : _current.clamp(0, found.length - 1);
      _foundIn = _controller.text;
    });
    _showFound();
  }

  /// Goes to the next match ([by] 1) or the previous one ([by] -1), past
  /// the last one to the first and the other way round, and selects it.
  /// While the current match is not yet selected, "next" selects it: it is
  /// the first one at or after the caret.
  void _step(int by) {
    if (!_mode.isEditing) {
      if (_readingFound.isEmpty) {
        return;
      }
      final int next = (_current + by) % _readingFound.length;
      setState(() => _current = next);
      _reading.currentState?.revealBlock(_readingFound[next].block);
      return;
    }
    if (_found.isEmpty) {
      return;
    }
    final TextMatch at = _found[_current];
    final TextSelection selection = _controller.selection;
    final bool onCurrent =
        selection.start == at.start && selection.end == at.end;
    final int next = by > 0 && !onCurrent
        ? _current
        : (_current + by) % _found.length;
    final TextMatch match = _found[next];
    setState(() => _current = next);
    // Only the selection moves; the text field's own edit callback, which
    // is what saves and what undo follows, is not involved.
    _controller.selection = TextSelection(
      baseOffset: match.start,
      extentOffset: match.end,
    );
    _showFound();
    _scrollEditorTo(match.start);
  }

  void _showFound() => _controller.showFound(<(int, int)>[
    for (final TextMatch m in _found) (m.start, m.end),
  ], current: _current);

  String get _findStatus {
    if (_findQuery.text.isEmpty) {
      return '';
    }
    final int count = _mode.isEditing ? _found.length : _readingFound.length;
    if (count == 0) {
      return 'No matches';
    }
    return '${_current + 1} of $count';
  }

  /// Scrolls the editor so that [offset] is in view, a third from the top
  /// when it was not; nothing else changes.
  void _scrollEditorTo(int offset) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final EditableTextState? field = _editorFocus.context
          ?.findAncestorStateOfType<EditableTextState>();
      if (!mounted || field == null || !_editorScroll.hasClients) {
        return;
      }
      final Rect caret = field.renderEditable.getLocalRectForCaret(
        TextPosition(offset: offset),
      );
      final ScrollPosition position = _editorScroll.position;
      final double viewport = position.viewportDimension;
      if (caret.top >= Space.l && caret.bottom <= viewport - Space.l) {
        return;
      }
      _editorScroll.jumpTo(
        (position.pixels + caret.top - viewport / 3).clamp(
          0.0,
          position.maxScrollExtent,
        ),
      );
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Shows the heading [anchor] (ADR-011, section 6): Reading scrolls to
  /// it, an editing mode scrolls to its line and puts the caret there
  /// without taking focus (so no keyboard appears). When no heading
  /// matches, the note stays at the top and a message says so.
  void revealHeading(String anchor) {
    _pendingHeading = anchor;
    if (_document != null) {
      _revealPendingHeading();
    }
  }

  void _revealPendingHeading() {
    final String? anchor = _pendingHeading;
    if (anchor == null) {
      return;
    }
    _pendingHeading = null;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        return;
      }
      final String text = _controller.text;
      final MarkdownDocument parsed;
      try {
        parsed = await widget.parser.parseNote(text);
      } on Object {
        return;
      }
      if (!mounted) {
        return;
      }
      final List<NoteHeading> headings = headingsOf(parsed);
      final int? index = resolveHeadingAnchor(headings, anchor);
      if (index == null) {
        _explain(
          'There is no heading "$anchor" in '
          '"${noteTitleOf(_document?.path ?? widget.path)}".',
        );
        return;
      }
      if (!_mode.isEditing) {
        _reading.currentState?.revealHeading(index);
        return;
      }
      final List<int>? starts = locateHeadingStarts(text, headings.length);
      if (starts == null || _controller.text != text) {
        _explain('The heading "$anchor" could not be placed in the text.');
        return;
      }
      _showEditorOffset(starts[index]);
    });
    // A post-frame callback runs only once a frame comes; a link to a
    // heading of this note changes nothing else that would bring one.
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Puts the caret at [offset] and scrolls its line to the top of the
  /// editor, without focusing it.
  void _showEditorOffset(int offset) {
    _controller.selection = TextSelection.collapsed(offset: offset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final EditableTextState? field = _editorFocus.context
          ?.findAncestorStateOfType<EditableTextState>();
      if (!mounted || field == null || !_editorScroll.hasClients) {
        return;
      }
      final Rect caret = field.renderEditable.getLocalRectForCaret(
        TextPosition(offset: offset),
      );
      final ScrollPosition position = _editorScroll.position;
      _editorScroll.jumpTo(
        (position.pixels + caret.top - Space.l).clamp(
          0.0,
          position.maxScrollExtent,
        ),
      );
    });
  }

  // --- [[ suggestions -------------------------------------------------------

  /// Follows the caret: suggests notes while it is in a link's target.
  void _updateLinkSuggestions() {
    final TextSelection selection = _controller.selection;
    final LinkCompletion? completion =
        _mode.isEditing &&
            _editorFocus.hasFocus &&
            selection.isValid &&
            selection.isCollapsed
        ? linkCompletionAt(_controller.text, selection.baseOffset)
        : null;
    if (completion == null || completion.start == _suggestionsDismissedAt) {
      if (completion == null) {
        _suggestionsDismissedAt = null;
      }
      _hideSuggestions();
      return;
    }
    final List<VaultPath>? notes = _suggestionNotes;
    if (notes == null) {
      _loadSuggestionNotes();
      return;
    }
    final List<TitleMatch> found = linkSuggestions(notes, completion.query);
    setState(() {
      _linkCompletion = completion;
      _suggestions = found;
      _suggestion = _suggestion.clamp(0, found.isEmpty ? 0 : found.length - 1);
    });
    _placeSuggestions();
  }

  void _loadSuggestionNotes() {
    if (_loadingSuggestionNotes) {
      return;
    }
    _loadingSuggestionNotes = true;
    unawaited(() async {
      try {
        final List<VaultPath> notes = await widget.notes.catalog.notes();
        if (mounted) {
          _suggestionNotes = notes;
          _updateLinkSuggestions();
        }
      } on StorageFailure {
        // No suggestions then; typing goes on as ever.
      } finally {
        _loadingSuggestionNotes = false;
      }
    }());
  }

  void _hideSuggestions() {
    if (_linkCompletion == null && _suggestions.isEmpty) {
      return;
    }
    setState(() {
      _linkCompletion = null;
      _suggestions = const <TitleMatch>[];
      _suggestion = 0;
      _suggestionAt = null;
    });
    // Listed again next time, so a note made meanwhile is there.
    _suggestionNotes = null;
  }

  /// Places the desktop list under the caret, or above it when there is
  /// no room below.
  void _placeSuggestions() {
    if (!_suggesting || PlumoDensity.of(context).isTouch) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final EditableTextState? field = _editorFocus.context
          ?.findAncestorStateOfType<EditableTextState>();
      final RenderBox? stack =
          _editorStack.currentContext?.findRenderObject() as RenderBox?;
      final LinkCompletion? completion = _linkCompletion;
      if (!mounted || field == null || stack == null || completion == null) {
        return;
      }
      final RenderEditable editable = field.renderEditable;
      final Rect caret = editable.getLocalRectForCaret(
        TextPosition(offset: _controller.selection.baseOffset),
      );
      final Offset below = stack.globalToLocal(
        editable.localToGlobal(caret.bottomLeft),
      );
      final Offset above = stack.globalToLocal(
        editable.localToGlobal(caret.topLeft),
      );
      final double height = _suggestions.length * 48 + Space.s;
      final double top = below.dy + height > stack.size.height
          ? (above.dy - height).clamp(0.0, stack.size.height)
          : below.dy;
      final double left = below.dx.clamp(
        0.0,
        (stack.size.width - LinkSuggestionList.width).clamp(
          0.0,
          double.infinity,
        ),
      );
      final Offset at = Offset(left, top);
      if (at != _suggestionAt) {
        setState(() => _suggestionAt = at);
      }
    });
  }

  void _moveSuggestion(int by) {
    if (_suggestions.isEmpty) {
      return;
    }
    setState(() => _suggestion = (_suggestion + by) % _suggestions.length);
  }

  void _dismissSuggestions() {
    _suggestionsDismissedAt = _linkCompletion?.start;
    _hideSuggestions();
  }

  /// Writes the link to suggestion [index]: its target is checked against
  /// the vault's files first, never taken from the catalog alone, and the
  /// edit is made only if nothing changed meanwhile, as one undoable step.
  Future<void> _chooseSuggestion(int index) async {
    final NoteDocument? document = _document;
    if (document == null || index >= _suggestions.length) {
      return;
    }
    final TitleMatch chosen = _suggestions[index];
    final TextEditingValue before = _controller.value;
    final String? target = await widget.notes.linkTargetFor(
      chosen.note,
      from: document.path,
    );
    if (!mounted) {
      return;
    }
    if (target == null) {
      _explain(
        '"${chosen.title}" cannot be linked: it was moved or deleted, or '
        'another note has the same name.',
      );
      _suggestionNotes = null;
      _updateLinkSuggestions();
      return;
    }
    final TextEditingValue now = _controller.value;
    if (now.text != before.text || now.selection != before.selection) {
      // Typed on, or moved, while the target was checked: suggest again for
      // what is there now instead of writing into it.
      return;
    }
    final LinkCompletion? completion = linkCompletionAt(
      now.text,
      now.selection.baseOffset,
    );
    if (completion == null) {
      return;
    }
    final ({String text, int caret}) done = applyLinkCompletion(
      now.text,
      completion,
      target,
    );
    // A fresh value with no composing range: text an input method was
    // composing is part of what the target replaces, and the input method
    // starts again after it.
    _applyEdit(
      document,
      TextEditingValue(
        text: done.text,
        selection: TextSelection.collapsed(offset: done.caret),
      ),
    );
  }

  void _explain(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// The notes that link to this one, in a bottom sheet (touch). Choosing
  /// one closes the sheet and opens that note.
  Future<void> _showBacklinks(NoteDocument document) async {
    final PlumoColors colors = PlumoColors.of(context);
    final VaultPath? chosen = await showModalBottomSheet<VaultPath>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: colors.raised,
      builder: (BuildContext context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.95,
        builder: (BuildContext context, ScrollController scroll) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.l),
              child: Text(
                'Backlinks to ${noteTitleOf(document.path)}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            Expanded(
              child: BacklinksView(
                index: switch (widget.notes.catalog) {
                  final VaultIndex index => index,
                  _ => null,
                },
                note: document.path,
                onOpen: (Backlink link) =>
                    Navigator.of(context).pop(link.source),
              ),
            ),
          ],
        ),
      ),
    );
    if (chosen != null && mounted) {
      _openLinked(chosen);
    }
  }

  /// Opens [note] for a followed link: a heading of this note is shown
  /// here, another note is opened by the host.
  void _openLinked(VaultPath note, {String? heading}) {
    if (note == _document?.path) {
      if (heading != null) {
        revealHeading(heading);
      }
      return;
    }
    final NoteOpener? open = widget.onOpenNote;
    if (open == null) {
      _explain('Links to other notes cannot be opened here.');
      return;
    }
    open(note, heading: heading);
  }

  void _followWikiLink(WikiLinkParts link, Offset position) {
    final NoteDocument? document = _document;
    if (document == null) {
      return;
    }
    unawaited(
      followWikiLink(
        context,
        link,
        position: position,
        from: document.path,
        notes: widget.notes,
        open: _openLinked,
        onCreated: () => _reading.currentState?.refreshLinks(),
      ),
    );
  }

  /// Ctrl+click on a wiki link or a tag in Source or Live Preview follows
  /// it, as a tap does in Reading (desktop). What is a tag is decided by
  /// the locator, the same rules the index uses, never by the styling.
  void _onEditorTap() {
    if (!HardwareKeyboard.instance.isControlPressed) {
      return;
    }
    final int offset = _controller.selection.baseOffset;
    for (final LocatedWikiLink link in locateWikiLinks(_controller.text)) {
      if (offset >= link.start && offset <= link.end) {
        _followWikiLink(link.parts, _lastPointer);
        return;
      }
    }
    final TagTap? openTag = widget.onOpenTag;
    if (openTag == null) {
      return;
    }
    for (final LocatedTag tag in locateTags(_controller.text)) {
      if (offset >= tag.start && offset <= tag.end) {
        openTag(tag.tag);
        return;
      }
    }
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
    if (document.path != _reportedPath) {
      // Renamed or moved, here or from the vault browser or tree.
      _reportedPath = document.path;
      widget.onPathChanged?.call(document.path);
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
    _publish();
  }

  void _flushBestEffort() => unawaited(_document?.flush());

  void _close() {
    if (_goneReported) {
      return;
    }
    _goneReported = true;
    widget.onGone?.call();
  }

  /// Saves the note so the pane can be closed. Completes with true when it
  /// may close: the note is saved or gone, or the user chose to discard
  /// edits that cannot be saved (they are then dropped when the pane is
  /// disposed). Completes with false when the user chose to stay.
  Future<bool> prepareToLeave() async {
    final NoteDocument? document = _document;
    if (document == null) {
      return true;
    }
    final bool saved = await document.flush();
    if (!mounted) {
      return true;
    }
    if (saved || document.state == SaveState.gone) {
      return true;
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
    if (discard == true) {
      _discardOnClose = true;
      return true;
    }
    return false;
  }

  Widget _editor(BuildContext context, NoteDocument document) {
    final MarkdownStyle look = MarkdownStyle.fromTheme(Theme.of(context));
    // The field spans the pane so that it scrolls from anywhere in it; its
    // padding keeps the text to the same centered column as Reading.
    final Offset? at = _suggestionAt;
    return Stack(
      key: _editorStack,
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) =>
              _field(document, look, look.sideInset(constraints.maxWidth)),
        ),
        // [[ suggestions at the caret, on desktop.
        if (_suggesting && at != null && !PlumoDensity.of(context).isTouch)
          Positioned(
            left: at.dx,
            top: at.dy,
            child: LinkSuggestionList(
              suggestions: _suggestions,
              selected: _suggestion,
              onChoose: (int i) => unawaited(_chooseSuggestion(i)),
            ),
          ),
      ],
    );
  }

  /// Applies an edit made by a key or a button rather than by typing: to
  /// the field (where the undo history records it) and to the note.
  void _applyEdit(NoteDocument document, TextEditingValue value) {
    _controller.value = value;
    document.edit(value.text);
  }

  Widget _field(NoteDocument document, MarkdownStyle look, double inset) {
    // Tab indents instead of moving focus out of the editor. Before, Tab
    // left the field, and a Space typed next pressed whatever control had
    // taken focus (the title, a mode button) instead of typing a space,
    // which showed most in indented code blocks.
    //
    // While [[ suggestions show, the arrows choose among them, Enter or Tab
    // writes the link, and Esc closes them.
    final bool suggesting = _suggesting && !PlumoDensity.of(context).isTouch;
    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        if (suggesting) ...const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.arrowDown): _SuggestionIntent(1),
          SingleActivator(LogicalKeyboardKey.arrowUp): _SuggestionIntent(-1),
          SingleActivator(LogicalKeyboardKey.enter): _SuggestionIntent(0),
          SingleActivator(LogicalKeyboardKey.numpadEnter): _SuggestionIntent(0),
          SingleActivator(LogicalKeyboardKey.tab): _SuggestionIntent(0),
          SingleActivator(LogicalKeyboardKey.escape): _SuggestionIntent(null),
        } else ...const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.tab): _IndentIntent(),
          SingleActivator(LogicalKeyboardKey.tab, shift: true):
              _OutdentIntent(),
        },
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _IndentIntent: CallbackAction<_IndentIntent>(
            onInvoke: (_) => _applyEdit(document, indent(_controller.value)),
          ),
          _OutdentIntent: CallbackAction<_OutdentIntent>(
            onInvoke: (_) => _applyEdit(document, outdent(_controller.value)),
          ),
          _SuggestionIntent: CallbackAction<_SuggestionIntent>(
            onInvoke: (_SuggestionIntent intent) {
              switch (intent.move) {
                case null:
                  _dismissSuggestions();
                case 0:
                  unawaited(_chooseSuggestion(_suggestion));
                case final int by:
                  _moveSuggestion(by);
              }
              return null;
            },
          ),
        },
        child: _textField(document, look, inset),
      ),
    );
  }

  /// The editor's right-click menu on desktop: the text actions the
  /// field offers now (with their keys), then Markdown formatting. Touch
  /// keeps the platform's selection toolbar.
  Widget _editorMenu(
    BuildContext context,
    NoteDocument document,
    EditableTextState field,
  ) {
    final List<ContextMenuEntry> text = <ContextMenuEntry>[
      for (final ContextMenuButtonItem item in field.contextMenuButtonItems)
        if (_textActions[item.type] case (
          final String label,
          final IconData icon,
          final String keys,
        ))
          ContextMenuAction(
            label: label,
            icon: icon,
            shortcut: keys,
            onSelected: () => item.onPressed?.call(),
          ),
    ];
    ContextMenuAction format(
      String label,
      IconData icon,
      TextEditingValue Function(TextEditingValue) edit,
    ) => ContextMenuAction(
      label: label,
      icon: icon,
      onSelected: () {
        field.hideToolbar();
        _applyEdit(document, edit(_controller.value));
      },
    );
    return AnchoredContextMenu(
      anchor: field.contextMenuAnchors.primaryAnchor,
      entries: <ContextMenuEntry>[
        ...text,
        if (text.isNotEmpty) const ContextMenuDivider(),
        format('Bold', PlumoIcons.bold, (v) => toggleInline(v, '**')),
        format('Italic', PlumoIcons.italic, (v) => toggleInline(v, '*')),
        format('Link', PlumoIcons.link, insertLink),
      ],
    );
  }

  Widget _textField(NoteDocument document, MarkdownStyle look, double inset) {
    final bool touch = PlumoDensity.of(context).isTouch;
    return Listener(
      onPointerDown: (PointerDownEvent event) => _lastPointer = event.position,
      child: _plainTextField(document, look, inset, touch),
    );
  }

  Widget _plainTextField(
    NoteDocument document,
    MarkdownStyle look,
    double inset,
    bool touch,
  ) {
    return TextField(
      onTap: touch ? null : _onEditorTap,
      // Also for a click right after another one, which would otherwise
      // count as part of a double click and not be reported.
      onTapAlwaysCalled: !touch,
      contextMenuBuilder: touch
          ? _platformMenu
          : (BuildContext context, EditableTextState field) =>
                _editorMenu(context, document, field),
      controller: _controller,
      undoController: _undo,
      focusNode: _editorFocus,
      scrollController: _editorScroll,
      onChanged: document.edit,
      autofocus: document.text.isEmpty && _mode.isEditing,
      expands: true,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      textAlignVertical: TextAlignVertical.top,
      style: _editingMode == EditorMode.source ? look.code : look.body,
      decoration: InputDecoration(
        // The editor is the page, not a field: no outline in any state,
        // which the theme's field borders would otherwise draw.
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        contentPadding: EdgeInsets.symmetric(
          horizontal: inset,
          vertical: look.pagePadding,
        ),
        hintText: 'Start writing',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool touch = PlumoDensity.of(context).isTouch;
    final NoteDocument? document = _document;
    final String? loadError = _loadError;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, control: true):
            _flushBestEffort,
        const SingleActivator(LogicalKeyboardKey.keyE, control: true):
            _toggleReading,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): openFind,
      },
      child: Focus(
        focusNode: _pageFocus,
        // So that the keys above work in a note that opens in Reading; the
        // editor takes the keyboard itself in a new, empty note.
        autofocus: !_mode.isEditing,
        child: Material(
          color: PlumoColors.of(context).canvas,
          child: Column(
            children: <Widget>[
              if (widget.showHeader)
                AppBar(
                  primary: widget.primary,
                  automaticallyImplyLeading: false,
                  leading: widget.leading,
                  title: _title(document),
                  actions: <Widget>[
                    // On desktop the save state is in the status bar.
                    if (document != null && touch)
                      _SaveIndicator(state: document.state),
                    // On desktop backlinks are in the workspace's panel.
                    if (document != null && touch)
                      IconButton(
                        onPressed: () => unawaited(_showBacklinks(document)),
                        tooltip: 'Backlinks',
                        icon: const Icon(PlumoIcons.backlinks),
                      ),
                    if (document != null) ...<Widget>[
                      IconButton(
                        onPressed: _toggleReading,
                        tooltip: _mode.isEditing ? 'Read' : 'Edit',
                        icon: Icon(
                          _mode.isEditing ? PlumoIcons.read : PlumoIcons.edit,
                        ),
                      ),
                      // The note's menu: how it is shown, and Find, which
                      // has no key to open it on a phone.
                      PopupMenuButton<VoidCallback>(
                        tooltip: 'View mode',
                        // Not the "more" icon: that one means actions on an
                        // item everywhere else.
                        icon: const Icon(PlumoIcons.viewMode),
                        onSelected: (VoidCallback run) => run(),
                        itemBuilder: (BuildContext context) =>
                            <PopupMenuEntry<VoidCallback>>[
                              for (final EditorMode mode in EditorMode.values)
                                CheckedPopupMenuItem<VoidCallback>(
                                  value: () => _setMode(mode),
                                  checked: mode == _mode,
                                  child: Text(mode.label),
                                ),
                              const PopupMenuDivider(height: Space.s),
                              PopupMenuItem<VoidCallback>(
                                value: openFind,
                                child: const ListTile(
                                  leading: Icon(PlumoIcons.search),
                                  title: Text('Find in note'),
                                ),
                              ),
                            ],
                      ),
                    ],
                    if (widget.onCloseRequested case final VoidCallback close)
                      IconButton(
                        tooltip: 'Close note',
                        icon: const Icon(PlumoIcons.close),
                        onPressed: close,
                      ),
                  ],
                ),
              Expanded(
                child: switch ((document, loadError)) {
                  (_, final String message?) => Center(
                    child: Padding(
                      padding: const EdgeInsets.all(Space.xl),
                      child: Text(message, textAlign: TextAlign.center),
                    ),
                  ),
                  (null, _) => const Center(child: CircularProgressIndicator()),
                  (final NoteDocument document, _) => Column(
                    children: <Widget>[
                      _Notice(document: document),
                      // In conflict, or a conflict's copy (ADR-018).
                      NoteConflictBanner(path: document.path),
                      if (widget.showLinkOffers &&
                          widget.notes.linkUpdates != null)
                        LinkUpdateOfferBar(notes: widget.notes),
                      if (_finding)
                        FindBar(
                          query: _findQuery,
                          focusNode: _findFocus,
                          status: _findStatus,
                          canMove: _mode.isEditing
                              ? _found.isNotEmpty
                              : _readingFound.isNotEmpty,
                          onChanged: (_) => _refind(),
                          onNext: () => _step(1),
                          onPrevious: () => _step(-1),
                          onClose: closeFind,
                        ),
                      Expanded(
                        // The editor stays in the tree while reading, so
                        // that its undo history, selection, and scroll
                        // position are there on return.
                        child: IndexedStack(
                          index: _mode.isEditing ? 0 : 1,
                          children: <Widget>[
                            _editor(context, document),
                            if (_mode.isEditing)
                              const SizedBox.shrink()
                            else
                              _ReadingPane(
                                key: _reading,
                                text: _controller.text,
                                parser: widget.parser,
                                notes: widget.notes,
                                from: document.path,
                                startFraction: _readingStartFraction,
                                onOpenLink: (String destination) =>
                                    unawaited(followLink(context, destination)),
                                onOpenWikiLink: _followWikiLink,
                                onOpenTag: widget.onOpenTag,
                                found: _finding && !_mode.isEditing
                                    ? _foundRangesIn
                                    : null,
                                onParsed: () {
                                  if (_finding && !_mode.isEditing) {
                                    _refindReading(keepCurrent: true);
                                  }
                                },
                              ),
                          ],
                        ),
                      ),
                      // On touch, formatting buttons above the keyboard.
                      if (touch && _mode.isEditing && _suggesting)
                        LinkSuggestionStrip(
                          suggestions: _suggestions,
                          onChoose: (int i) => unawaited(_chooseSuggestion(i)),
                        )
                      else if (touch && _mode.isEditing)
                        MarkdownToolbar(
                          controller: _controller,
                          undo: _undo,
                          onEdit: (TextEditingValue value) =>
                              _applyEdit(document, value),
                        ),
                    ],
                  ),
                },
              ),
              if (document != null && !touch)
                _StatusBar(
                  state: document.state,
                  words: _wordCount(_controller.text),
                  mode: _mode,
                  index: switch (widget.notes.catalog) {
                    final VaultIndex index => index,
                    _ => null,
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

final RegExp _word = RegExp(r'\S+');

int _wordCount(String text) => _word.allMatches(text).length;

/// The strip under a note on desktop: save state in words, word count,
/// and the mode. Quiet chrome; nothing in it needs a click.
class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.state,
    required this.words,
    required this.mode,
    required this.index,
  });

  final SaveState state;
  final int words;
  final EditorMode mode;

  /// The vault's index, whose work is shown while it updates.
  final VaultIndex? index;

  @override
  Widget build(BuildContext context) {
    final VaultIndex? index = this.index;
    return BarStrip(
      child: Row(
        children: <Widget>[
          _SaveIndicator(state: state, compact: true),
          const Spacer(),
          if (index != null)
            StreamBuilder<bool>(
              stream: index.busyChanges,
              initialData: index.busy,
              builder: (BuildContext context, AsyncSnapshot<bool> busy) =>
                  busy.data ?? false
                  // Notes stay editable; links and lists may lag a moment.
                  ? const Padding(
                      padding: EdgeInsets.only(right: Space.l),
                      child: Text('Updating index'),
                    )
                  : const SizedBox.shrink(),
            ),
          Text(words == 1 ? '1 word' : '$words words'),
          const SizedBox(width: Space.l),
          Text(mode.label),
        ],
      ),
    );
  }
}

/// Shows the note's text rendered. It keeps the last rendered document on
/// screen while a newer text is being parsed.
class _ReadingPane extends StatefulWidget {
  const _ReadingPane({
    super.key,
    required this.text,
    required this.parser,
    required this.notes,
    required this.from,
    required this.startFraction,
    required this.onOpenLink,
    required this.onOpenWikiLink,
    this.onOpenTag,
    this.found,
    this.onParsed,
  });

  final String text;
  final MarkdownParser parser;

  /// Matches of Find in note to highlight.
  final FoundRanges? found;

  /// Called after the text was formatted again.
  final VoidCallback? onParsed;

  /// For the look of wiki links: where each one leads from [from].
  final NoteService notes;
  final VaultPath from;

  /// Where to start, as a fraction of the scrollable height, so that the
  /// reader lands near the part that was being edited.
  final double startFraction;
  final ValueChanged<String> onOpenLink;
  final WikiLinkTap onOpenWikiLink;
  final TagTap? onOpenTag;

  @override
  State<_ReadingPane> createState() => _ReadingPaneState();
}

class _ReadingPaneState extends State<_ReadingPane> {
  final ScrollController _scroll = ScrollController();
  MarkdownDocument? _document;
  bool _failed = false;

  /// The vault's notes, for drawing each wiki link as resolved, ambiguous,
  /// or unresolved. Until it is loaded, links look resolved.
  NoteLinkResolver? _resolver;

  /// The block to scroll to, and the key it carries once built.
  int? _revealBlock;
  final GlobalKey _revealKey = GlobalKey();
  int? _pendingHeading;

  @override
  void initState() {
    super.initState();
    unawaited(_parse(first: true));
    refreshLinks();
  }

  /// Lists the vault's notes again, after one was created.
  void refreshLinks() {
    unawaited(() async {
      try {
        final NoteLinkResolver resolver = await loadLinkResolver(
          widget.notes.catalog,
        );
        if (mounted) {
          setState(() => _resolver = resolver);
        }
      } on StorageFailure {
        // Links keep their plain look; following one reports the problem.
      }
    }());
  }

  WikiLinkState _stateOf(WikiLinkParts link) {
    final NoteLinkResolver? resolver = _resolver;
    if (resolver == null) {
      return WikiLinkState.resolved;
    }
    return switch (resolver.resolve(link.target, from: widget.from)) {
      ResolvedLink() => WikiLinkState.resolved,
      AmbiguousLink() => WikiLinkState.ambiguous,
      UnresolvedLink() || InvalidLink() => WikiLinkState.unresolved,
    };
  }

  /// Scrolls heading [headingIndex] (as `headingsOf` counts them) to the
  /// top. Blocks are built lazily, so this jumps near the block first and
  /// then lets it scroll exactly into view once it is built.
  void revealHeading(int headingIndex) {
    final MarkdownDocument? document = _document;
    if (document == null) {
      // Still parsing: shown when the parse is done.
      _pendingHeading = headingIndex;
      return;
    }
    final int? block = blockOfHeading(document, headingIndex);
    if (block == null) {
      return;
    }
    revealBlock(block);
  }

  /// The note as formatted, once it is.
  MarkdownDocument? get document => _document;

  /// Scrolls top-level [block] to the top, as [revealHeading] does.
  void revealBlock(int block) {
    final MarkdownDocument? document = _document;
    if (document == null) {
      return;
    }
    setState(() => _revealBlock = block);
    void attempt(int tries) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) {
          return;
        }
        final BuildContext? target = _revealKey.currentContext;
        if (target != null) {
          unawaited(Scrollable.ensureVisible(target));
          return;
        }
        if (tries == 0) {
          return;
        }
        final ScrollPosition position = _scroll.position;
        _scroll.jumpTo(
          (position.maxScrollExtent * block / document.blocks.length).clamp(
            0.0,
            position.maxScrollExtent,
          ),
        );
        attempt(tries - 1);
      });
      WidgetsBinding.instance.scheduleFrame();
    }

    attempt(8);
  }

  @override
  void didUpdateWidget(_ReadingPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) {
      unawaited(_parse(first: false));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _parse({required bool first}) async {
    final String text = widget.text;
    MarkdownDocument? document;
    try {
      document = await widget.parser.parseNote(text);
    } on Object {
      // Reported below; the note itself is untouched and still editable.
      document = null;
    }
    if (!mounted || text != widget.text) {
      // A newer text is being parsed.
      return;
    }
    setState(() {
      _document = document ?? _document;
      _failed = document == null;
    });
    if (document != null) {
      widget.onParsed?.call();
    }
    final int? pending = _pendingHeading;
    if (document != null && pending != null) {
      _pendingHeading = null;
      revealHeading(pending);
      return;
    }
    if (first && document != null && widget.startFraction > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(
            widget.startFraction * _scroll.position.maxScrollExtent,
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final MarkdownDocument? document = _document;
    if (_failed) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(Space.xl),
          child: Text(
            'This note could not be shown as formatted text. '
            'Switch to Source to see it.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (document == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return MarkdownView(
      document: document,
      scrollController: _scroll,
      onOpenLink: widget.onOpenLink,
      onOpenWikiLink: widget.onOpenWikiLink,
      onOpenTag: widget.onOpenTag,
      wikiLinkState: _stateOf,
      revealBlock: _revealBlock,
      revealKey: _revealKey,
      found: widget.found,
    );
  }
}

/// A match of Find in note in Reading: where in which run of text.
/// A match of Find in Reading. [source] is its start in the note's source
/// where the text is shown as written (the properties block), else null.
typedef _ReadingMatch = ({
  int block,
  Object container,
  int start,
  int end,
  int? source,
});

/// Save state as an icon plus words, so it does not depend on color.
class _SaveIndicator extends StatelessWidget {
  const _SaveIndicator({required this.state, this.compact = false});

  final SaveState state;

  /// In the status bar: no side padding.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final (IconData icon, String label, Color tint)? shown = switch (state) {
      SaveState.clean || SaveState.gone => null,
      SaveState.dirty ||
      SaveState.saving => (PlumoIcons.saving, 'Saving…', colors.textMuted),
      SaveState.saved => (PlumoIcons.saved, 'Saved', colors.success),
      SaveState.failed => (PlumoIcons.error, 'Save failed', colors.danger),
      SaveState.changedOnDisk => (
        PlumoIcons.warning,
        'Not saved',
        colors.warning,
      ),
    };
    if (shown == null) {
      return const SizedBox.shrink();
    }
    final Widget icon = Icon(
      shown.$1,
      size: PlumoDensity.of(context).iconSize,
      color: shown.$3,
    );
    // In a phone's header with very large text, the words would push the
    // actions off the screen: the icon stays, its shape still tells the
    // state apart (not color alone), and the words become its tooltip and
    // what a screen reader says. A failure is also explained in a notice.
    if (!compact && MediaQuery.textScalerOf(context).scale(1) > 1.5) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.s),
        child: Tooltip(
          message: shown.$2,
          child: Semantics(label: shown.$2, child: icon),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 0 : Space.m),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          icon,
          const SizedBox(width: Space.xs),
          Text(
            shown.$2,
            style: PlumoTypography.of(context).small
                .copyWith(color: colors.textMuted),
          ),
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
    return switch (document.state) {
      SaveState.failed => NoticeBar(
        tone: NoticeTone.danger,
        message: 'This note could not be saved. ${detail ?? ''}',
        actions: <Widget>[
          TextButton(onPressed: document.flush, child: const Text('Retry')),
        ],
      ),
      SaveState.changedOnDisk => NoticeBar(
        tone: NoticeTone.warning,
        message: <String>[
          document.diskVersionMissing
              ? 'This note was deleted outside Plumo.'
              : 'This note was changed outside Plumo.',
          'Your edits are not saved.',
          ?detail,
        ].join(' '),
        actions: <Widget>[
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
      _ => const SizedBox.shrink(),
    };
  }
}

/// A key while [[ suggestions show: move by [move], 0 to choose, or null
/// to close them.
class _SuggestionIntent extends Intent {
  const _SuggestionIntent(this.move);

  final int? move;
}

class _IndentIntent extends Intent {
  const _IndentIntent();
}

class _OutdentIntent extends Intent {
  const _OutdentIntent();
}

Widget _platformMenu(BuildContext context, EditableTextState field) =>
    AdaptiveTextSelectionToolbar.editableText(editableTextState: field);

/// The text actions of the desktop editor menu, by the field's own type.
const Map<ContextMenuButtonType, (String, IconData, String)> _textActions =
    <ContextMenuButtonType, (String, IconData, String)>{
      ContextMenuButtonType.cut: ('Cut', PlumoIcons.cut, 'Ctrl+X'),
      ContextMenuButtonType.copy: ('Copy', PlumoIcons.copy, 'Ctrl+C'),
      ContextMenuButtonType.paste: ('Paste', PlumoIcons.paste, 'Ctrl+V'),
      ContextMenuButtonType.selectAll: (
        'Select all',
        PlumoIcons.selectAll,
        'Ctrl+A',
      ),
    };
