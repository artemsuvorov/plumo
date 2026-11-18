import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/title_search.dart';

/// The search panel of the sidebar: a field and the notes whose titles
/// match, until M4 brings full-text search.
///
/// Keyboard: type, Up and Down move through the results, Enter opens the
/// highlighted note (the panel stays, so several can be opened), Escape
/// clears the field, and on an empty field closes the panel.
///
/// The notes come from [loadNotes] when the panel opens and again each
/// time [changes] notifies (the folder tree), so renamed, moved, and new
/// notes are found.
class TitleSearchPanel extends StatefulWidget {
  const TitleSearchPanel({
    super.key,
    required this.loadNotes,
    required this.changes,
    required this.onOpen,
    required this.onClose,
  });

  final Future<List<VaultPath>> Function() loadNotes;
  final Listenable changes;
  final ValueChanged<VaultPath> onOpen;
  final VoidCallback onClose;

  @override
  State<TitleSearchPanel> createState() => TitleSearchPanelState();
}

class TitleSearchPanelState extends State<TitleSearchPanel> {
  final TextEditingController _query = TextEditingController();
  final FocusNode _field = FocusNode(debugLabel: 'Search note titles');
  final ScrollController _scroll = ScrollController();

  List<VaultPath> _notes = const <VaultPath>[];
  List<TitleMatch> _matches = const <TitleMatch>[];
  String? _failure;
  int _highlighted = 0;

  /// Counts loads, so an older load that finishes late is ignored.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.changes.addListener(_reload);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(TitleSearchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.changes != widget.changes) {
      oldWidget.changes.removeListener(_reload);
      widget.changes.addListener(_reload);
      _reload();
    }
  }

  @override
  void dispose() {
    widget.changes.removeListener(_reload);
    _query.dispose();
    _field.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Puts the keyboard in the field and selects what is typed there, as
  /// pressing the search shortcut again does.
  void focus() {
    _field.requestFocus();
    _query.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _query.text.length,
    );
  }

  void _reload() => unawaited(_load());

  Future<void> _load() async {
    final int generation = ++_generation;
    try {
      final List<VaultPath> notes = await widget.loadNotes();
      if (!mounted || generation != _generation) {
        return;
      }
      setState(() {
        _notes = notes;
        _failure = null;
        _match();
      });
    } on StorageFailure catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _failure = error.message);
      }
    }
  }

  void _match() {
    _matches = _query.text.trim().isEmpty
        ? const <TitleMatch>[]
        : matchTitles(_notes, _query.text);
    _highlighted = _highlighted.clamp(
      0,
      _matches.isEmpty ? 0 : _matches.length - 1,
    );
  }

  void _onQuery(String _) => setState(() {
    _highlighted = 0;
    _match();
  });

  void _move(int by) {
    if (_matches.isEmpty) {
      return;
    }
    setState(() => _highlighted = (_highlighted + by) % _matches.length);
    final double row = PlumoDensity.of(context).rowHeight;
    if (_scroll.hasClients) {
      final ScrollPosition position = _scroll.position;
      final double top = _highlighted * row;
      if (top < position.pixels) {
        _scroll.jumpTo(top);
      } else if (top + row > position.pixels + position.viewportDimension) {
        _scroll.jumpTo(top + row - position.viewportDimension);
      }
    }
  }

  void _openHighlighted() {
    if (_matches.isNotEmpty) {
      widget.onOpen(_matches[_highlighted].note);
    }
  }

  void _escape() {
    if (_query.text.isEmpty) {
      widget.onClose();
    } else {
      _query.clear();
      _onQuery('');
    }
  }

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    final String? failure = _failure;
    final bool typed = _query.text.trim().isNotEmpty;
    final String status = !typed
        ? 'Type to search note titles'
        : switch (_matches.length) {
            0 => 'No note title matches',
            1 => '1 note',
            final int n => '$n notes',
          };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.s, Space.xs, Space.xs, 0),
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _move(1),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _move(-1),
              const SingleActivator(LogicalKeyboardKey.escape): _escape,
            },
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _query,
                    focusNode: _field,
                    autofocus: true,
                    decoration: const InputDecoration(
                      hintText: 'Search note titles',
                      prefixIcon: Icon(PlumoIcons.search),
                    ),
                    onChanged: _onQuery,
                    onSubmitted: (_) {
                      _openHighlighted();
                      _field.requestFocus();
                    },
                  ),
                ),
                IconButton(
                  tooltip: 'Close search',
                  onPressed: widget.onClose,
                  icon: const Icon(PlumoIcons.close),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.m,
            Space.s,
            Space.m,
            Space.xs,
          ),
          child: Semantics(
            liveRegion: true,
            child: Text(
              status,
              style: type.small.copyWith(color: colors.textMuted),
            ),
          ),
        ),
        if (failure != null)
          NoticeBar(tone: NoticeTone.danger, message: failure),
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(horizontal: Space.xs),
            itemCount: _matches.length,
            itemExtent: PlumoDensity.of(context).rowHeight,
            itemBuilder: (BuildContext context, int index) => _ResultRow(
              match: _matches[index],
              highlighted: index == _highlighted,
              onTap: () {
                setState(() => _highlighted = index);
                widget.onOpen(_matches[index].note);
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({
    required this.match,
    required this.highlighted,
    required this.onTap,
  });

  final TitleMatch match;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final TextStyle body = PlumoTypography.of(context).body
        .copyWith(color: colors.text);
    final VaultPath folder = match.note.parent;
    return Material(
      color: highlighted ? colors.selected : Colors.transparent,
      borderRadius: Radii.rowRadius,
      child: InkWell(
        borderRadius: Radii.rowRadius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.s),
          child: Row(
            children: <Widget>[
              Icon(PlumoIcons.note, size: density.iconSize),
              const SizedBox(width: Space.s),
              Flexible(
                child: MatchedText(
                  text: match.title,
                  matched: match.ranges,
                  style: body,
                ),
              ),
              if (!folder.isRoot) ...<Widget>[
                const SizedBox(width: Space.s),
                Flexible(
                  child: Text(
                    folder.toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: body.copyWith(color: colors.textMuted),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
