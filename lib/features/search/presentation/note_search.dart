import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../index/application/vault_index.dart';
import '../../index/domain/search_hit.dart';
import '../../notes/domain/entry_name.dart';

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
  NoteSearchState _state = NoteSearchState.empty;
  int _asked = 0;
  bool _disposed = false;

  String get query => _query;
  List<SearchHit> get hits => _hits;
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

  void _set(List<SearchHit> hits, NoteSearchState state) {
    _hits = hits;
    _state = state;
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// What the live status line says.
  String get status => switch (state) {
    NoteSearchState.empty => 'Type to search notes',
    NoteSearchState.unavailable =>
      'Search needs the search index, which could not be started.',
    NoteSearchState.waiting =>
      'The search index is updating. Results appear when it is ready.',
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
