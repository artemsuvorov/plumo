import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../index/application/vault_index.dart';
import '../../index/domain/search_hit.dart';
import '../../index/domain/tag_summary.dart';
import '../../vaults/domain/vault_path.dart';
import 'note_search.dart';

/// The search panel of the sidebar (Windows): a field and the notes whose
/// titles or text contain every word typed, from the vault's index.
///
/// Keyboard: type, Up and Down move through the results, Enter opens the
/// highlighted note (the panel stays, so several can be opened), Escape
/// clears the field, and on an empty field closes the panel. A query that
/// starts with `#` lists tags; Enter on one shows its notes.
class SearchPanel extends StatefulWidget {
  const SearchPanel({
    super.key,
    required this.index,
    required this.onOpen,
    required this.onClose,
    this.initialQuery = '',
  });

  /// What the field holds when the panel opens.
  final String initialQuery;

  /// The vault's index; without one, search is unavailable.
  final VaultIndex? index;
  final ValueChanged<VaultPath> onOpen;
  final VoidCallback onClose;

  @override
  State<SearchPanel> createState() => SearchPanelState();
}

class SearchPanelState extends State<SearchPanel> {
  late final TextEditingController _query = TextEditingController(
    text: widget.initialQuery,
  );
  final FocusNode _field = FocusNode(debugLabel: 'Search notes');
  final ScrollController _scroll = ScrollController();
  late NoteSearch _search = NoteSearch(widget.index)..addListener(_changed);
  int _highlighted = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.isNotEmpty) {
      _search.search(widget.initialQuery);
    }
  }

  /// How many rows are shown: tags, or notes.
  int get _count =>
      _search.tags.isNotEmpty ? _search.tags.length : _search.hits.length;

  @override
  void didUpdateWidget(SearchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      _search.dispose();
      _search = NoteSearch(widget.index)..addListener(_changed);
      _search.search(_query.text);
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _query.dispose();
    _field.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() => setState(() {
    _highlighted = _highlighted.clamp(0, _count == 0 ? 0 : _count - 1);
  });

  /// Puts the keyboard in the field and selects what is typed there, as
  /// pressing the search shortcut again does.
  void focus() {
    _field.requestFocus();
    _query.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _query.text.length,
    );
  }

  /// Shows the results for [query], as if it had been typed.
  void searchFor(String query) {
    _query.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    _onQuery(query);
  }

  void _onQuery(String query) {
    _highlighted = 0;
    _search.search(query);
  }

  void _move(int by) {
    final int count = _count;
    if (count == 0) {
      return;
    }
    setState(() => _highlighted = (_highlighted + by) % count);
    final double row = SearchResultRow.heightOf(context);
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
    final List<TagSummary> tags = _search.tags;
    final List<SearchHit> hits = _search.hits;
    if (tags.isNotEmpty) {
      searchFor('#${tags[_highlighted].label}');
    } else if (hits.isNotEmpty) {
      widget.onOpen(hits[_highlighted].note);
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
    final List<SearchHit> hits = _search.hits;
    final List<TagSummary> tags = _search.tags;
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
                      hintText: 'Search notes',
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
              _search.status,
              style: type.small.copyWith(color: colors.textMuted),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(horizontal: Space.xs),
            itemCount: _count,
            itemExtent: SearchResultRow.heightOf(context),
            itemBuilder: (BuildContext context, int index) => tags.isNotEmpty
                ? TagResultRow(
                    tag: tags[index],
                    highlighted: index == _highlighted,
                    onTap: () => searchFor('#${tags[index].label}'),
                  )
                : SearchResultRow(
                    hit: hits[index],
                    highlighted: index == _highlighted,
                    onTap: () {
                      setState(() => _highlighted = index);
                      widget.onOpen(hits[index].note);
                    },
                  ),
          ),
        ),
      ],
    );
  }
}
