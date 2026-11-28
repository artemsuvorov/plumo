import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../index/application/vault_index.dart';
import '../../index/domain/search_hit.dart';
import '../../index/domain/tag_summary.dart';
import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/vault_path.dart';
import 'note_search.dart';
import '../../sync/presentation/vault_marks.dart';

/// Search on a phone: a full screen with the field in the top bar and the
/// notes whose titles or text contain every word typed below, from the
/// vault's index. Choosing a note opens it; back returns here with the
/// query kept, and back again to the folder. A query that starts with `#`
/// lists tags; choosing one shows its notes.
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.index,
    required this.onOpen,
    this.initialQuery = '',
  });

  /// What the field holds when the screen opens.
  final String initialQuery;

  /// The vault's index; without one, search is unavailable.
  final VaultIndex? index;

  /// Opens a note; the screen waits until it is closed.
  final Future<void> Function(VaultPath note) onOpen;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final TextEditingController _query = TextEditingController(
    text: widget.initialQuery,
  );
  late final NoteSearch _search = NoteSearch(widget.index)
    ..addListener(() => setState(() {}));

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.isNotEmpty) {
      _search.search(widget.initialQuery);
    }
  }

  void _searchFor(String query) {
    _query.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    _search.search(query);
  }

  @override
  void dispose() {
    _search.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    final bool typed = _query.text.trim().isNotEmpty;
    final List<SearchHit> hits = _search.hits;
    final List<TagSummary> tags = _search.tags;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _query,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: 'Search notes',
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
          ),
          onChanged: _search.search,
        ),
        actions: <Widget>[
          if (typed)
            IconButton(
              tooltip: 'Clear',
              onPressed: () {
                _query.clear();
                _search.search('');
              },
              icon: const Icon(PlumoIcons.close),
            ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.l,
              Space.s,
              Space.l,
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
              itemCount: tags.isNotEmpty ? tags.length : hits.length,
              itemBuilder: (BuildContext context, int index) {
                if (tags.isNotEmpty) {
                  final TagSummary tag = tags[index];
                  return ListTile(
                    leading: const Icon(PlumoIcons.tag),
                    title: Text(tag.label),
                    trailing: Text(
                      tag.noteCount == 1 ? '1 note' : '${tag.noteCount} notes',
                    ),
                    onTap: () => _searchFor('#${tag.label}'),
                  );
                }
                final SearchHit hit = hits[index];
                final VaultPath folder = hit.note.parent;
                return ListTile(
                  leading: const Icon(PlumoIcons.note),
                  title: Text(
                    noteTitleOf(hit.note),
                    style: TextStyle(
                      fontWeight: hit.inTitle ? FontWeight.w600 : null,
                    ),
                  ),
                  trailing: PathMarks(path: hit.note),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      if (!folder.isRoot) Text('$folder'),
                      if (hit.snippet.isNotEmpty)
                        MatchedText(
                          text: hit.snippet,
                          matched: hit.matched,
                          style: type.small.copyWith(color: colors.textMuted),
                        ),
                    ],
                  ),
                  onTap: () => unawaited(widget.onOpen(hit.note)),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
