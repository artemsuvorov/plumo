import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../index/application/vault_index.dart';
import '../../index/domain/search_hit.dart';
import '../../index/domain/tag_summary.dart';
import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';
import '../../sync/presentation/vault_marks.dart';

/// Where a search stands.
enum NoteSearchState {
  /// Nothing typed.
  empty,

  /// Results for what is typed are shown.
  done,

  /// The index cannot answer yet (opening, rebuilding, or dirty); the
  /// search runs again when it is ready.
  waiting,

  /// There is no index for this vault; nothing is searched.
  unavailable,
}

/// Full-text search over a vault's index, shared by the sidebar panel on
/// Windows and the search screen on Android (ADR-012). Every query goes to
/// the index; nothing scans the files. The search runs again whenever the
/// index has caught up with a change, so results follow edits, renames,
/// moves, and deletions.
///
/// A query that starts with `#` finds by tag (ADR-019, section 10). Until
/// it names a tag of the vault exactly, it lists the tags whose key
/// starts with what follows the `#`, with their note counts; once it does,
/// it lists the notes with that tag or one nested below it.
class NoteSearch extends ChangeNotifier {
  NoteSearch(this._index) {
    _busy = _index?.busyChanges.listen((bool busy) {
      if (!busy) {
        unawaited(_run());
      }
    });
  }

  final VaultIndex? _index;
  StreamSubscription<bool>? _busy;
  String _query = '';
  List<SearchHit> _hits = const <SearchHit>[];
  List<TagSummary> _tags = const <TagSummary>[];
  String? _tag;
  NoteSearchState _state = NoteSearchState.empty;
  int _asked = 0;
  bool _disposed = false;

  String get query => _query;
  List<SearchHit> get hits => _hits;

  /// The tags a `#` query lists; empty otherwise, and once it names a tag.
  List<TagSummary> get tags => _tags;

  /// The label of the tag whose notes [hits] are, or null.
  String? get tag => _tag;

  /// Whether the query finds by tag.
  bool get byTag => _query.trimLeft().startsWith('#');
  NoteSearchState get state => _index == null && _query.trim().isNotEmpty
      ? NoteSearchState.unavailable
      : _state;

  /// Searches for [query].
  void search(String query) {
    _query = query;
    unawaited(_run());
  }

  Future<void> _run() async {
    final int asked = ++_asked;
    final VaultIndex? index = _index;
    if (_query.trim().isEmpty || index == null) {
      _set(const <SearchHit>[], NoteSearchState.empty);
      return;
    }
    if (byTag) {
      await _runByTag(index, asked);
      return;
    }
    final List<SearchHit>? hits = await index.search(_query);
    if (_disposed || asked != _asked) {
      return; // A newer search is on its way.
    }
    if (hits == null) {
      _set(_hits, NoteSearchState.waiting);
    } else {
      _set(hits, NoteSearchState.done);
    }
  }

  Future<void> _runByTag(VaultIndex index, int asked) async {
    final String key = nameKey(_query.trim().substring(1));
    final List<TagSummary>? all = await index.tags();
    if (_disposed || asked != _asked) {
      return;
    }
    if (all == null) {
      _set(_hits, NoteSearchState.waiting, tags: _tags, tag: _tag);
      return;
    }
    final TagSummary? named = key.isEmpty
        ? null
        : all.where((TagSummary t) => t.key == key).firstOrNull;
    if (named == null) {
      _set(
        const <SearchHit>[],
        NoteSearchState.done,
        tags: <TagSummary>[
          for (final TagSummary t in all)
            if (t.key.startsWith(key)) t,
        ],
      );
      return;
    }
    final List<VaultPath>? notes = await index.notesWithTag(named.key);
    if (_disposed || asked != _asked) {
      return;
    }
    if (notes == null) {
      _set(_hits, NoteSearchState.waiting, tags: _tags, tag: _tag);
      return;
    }
    _set(
      <SearchHit>[
        for (final VaultPath note in notes)
          SearchHit(
            note: note,
            inTitle: false,
            snippet: '',
            matched: const <(int, int)>[],
          ),
      ],
      NoteSearchState.done,
      tag: named.label,
    );
  }

  void _set(
    List<SearchHit> hits,
    NoteSearchState state, {
    List<TagSummary> tags = const <TagSummary>[],
    String? tag,
  }) {
    _hits = hits;
    _tags = tags;
    _tag = tag;
    _state = state;
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// What the live status line says.
  String get status => switch (state) {
    NoteSearchState.empty => 'Type to search notes, or # to find by tag',
    NoteSearchState.unavailable =>
      'Search needs the search index, which could not be started.',
    NoteSearchState.waiting =>
      'The search index is updating. Results appear when it is ready.',
    NoteSearchState.done when _tag != null => switch (_hits.length) {
      1 => '1 note tagged #$_tag',
      final int n => '$n notes tagged #$_tag',
    },
    NoteSearchState.done when byTag => switch (_tags.length) {
      0 => 'No tag matches',
      1 => '1 tag',
      final int n => '$n tags',
    },
    NoteSearchState.done => switch (_hits.length) {
      0 => 'No note matches',
      1 => '1 note',
      final int n => '$n notes',
    },
  };

  @override
  void dispose() {
    _disposed = true;
    unawaited(_busy?.cancel());
    super.dispose();
  }
}

/// One tag a `#` query lists: its label and how many notes finding it
/// gives. Rows are as tall as [SearchResultRow], so lists of either kind
/// scroll alike.
class TagResultRow extends StatelessWidget {
  const TagResultRow({
    super.key,
    required this.tag,
    required this.highlighted,
    required this.onTap,
  });

  final TagSummary tag;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    final TextStyle body = type.body.copyWith(color: colors.text);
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
              Icon(PlumoIcons.tag, size: density.iconSize),
              const SizedBox(width: Space.s),
              Expanded(
                child: Text(
                  tag.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: body,
                ),
              ),
              Text(
                tag.noteCount == 1 ? '1 note' : '${tag.noteCount} notes',
                style: type.small.copyWith(color: colors.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One search result: the note's title and folder, and under it the words
/// around the match with the matched words in bold.
class SearchResultRow extends StatelessWidget {
  const SearchResultRow({
    super.key,
    required this.hit,
    required this.highlighted,
    required this.onTap,
  });

  final SearchHit hit;
  final bool highlighted;
  final VoidCallback onTap;

  /// The height of a row: two lines.
  static double heightOf(BuildContext context) =>
      PlumoDensity.of(context).rowHeight * 2;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    final TextStyle body = type.body.copyWith(color: colors.text);
    final TextStyle muted = type.small.copyWith(color: colors.textMuted);
    return Material(
      color: highlighted ? colors.selected : Colors.transparent,
      borderRadius: Radii.rowRadius,
      child: InkWell(
        borderRadius: Radii.rowRadius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.s),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(PlumoIcons.note, size: density.iconSize),
                  const SizedBox(width: Space.s),
                  Flexible(
                    child: Text(
                      noteTitleOf(hit.note),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: body.copyWith(
                        fontWeight: hit.inTitle ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                  PathMarks(path: hit.note),
                  if (!hit.note.parent.isRoot) ...<Widget>[
                    const SizedBox(width: Space.s),
                    Flexible(
                      child: Text(
                        '${hit.note.parent}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: body.copyWith(color: colors.textMuted),
                      ),
                    ),
                  ],
                ],
              ),
              if (hit.snippet.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(left: density.iconSize + Space.s),
                  child: MatchedText(
                    text: hit.snippet,
                    matched: hit.matched,
                    style: muted,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
