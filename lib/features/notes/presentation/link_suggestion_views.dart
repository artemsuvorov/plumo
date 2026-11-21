import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../search/domain/title_search.dart';
import '../../vaults/domain/vault_path.dart';

/// Where a suggested note lives, for telling notes of the same title apart.
String _folderOf(VaultPath note) =>
    note.parent.isRoot ? 'the vault' : '${note.parent}';

/// The `[[` suggestions as a list at the caret (desktop): the title, with
/// the typed part in bold, and its folder. Clicking never takes focus from
/// the editor, so typing goes on where it was.
class LinkSuggestionList extends StatelessWidget {
  const LinkSuggestionList({
    super.key,
    required this.suggestions,
    required this.selected,
    required this.onChoose,
  });

  final List<TitleMatch> suggestions;
  final int selected;
  final ValueChanged<int> onChoose;

  /// Width of the list.
  static const double width = 320;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    return TextFieldTapRegion(
      child: ExcludeFocus(
        child: Semantics(
          container: true,
          liveRegion: true,
          label:
              '${suggestions.length} '
              '${suggestions.length == 1 ? 'note' : 'notes'} to link',
          child: Material(
            color: colors.raised,
            elevation: 4,
            borderRadius: Radii.menuRadius,
            child: SizedBox(
              width: width,
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: Space.xs),
                children: <Widget>[
                  for (final (int i, TitleMatch match) in suggestions.indexed)
                    Semantics(
                      selected: i == selected,
                      button: true,
                      child: InkWell(
                        onTap: () => onChoose(i),
                        child: Container(
                          color: i == selected ? colors.selected : null,
                          constraints: BoxConstraints(
                            minHeight: density.rowHeight,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.m,
                            vertical: Space.xs,
                          ),
                          alignment: Alignment.centerLeft,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              _MatchedTitle(match: match),
                              Text(
                                _folderOf(match.note),
                                style: type.small.copyWith(
                                  color: colors.textMuted,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The `[[` suggestions as a row above the soft keyboard (touch), in place
/// of the formatting buttons while they apply. Tapping one never takes
/// focus from the editor, so the keyboard stays up.
class LinkSuggestionStrip extends StatelessWidget {
  const LinkSuggestionStrip({
    super.key,
    required this.suggestions,
    required this.onChoose,
  });

  final List<TitleMatch> suggestions;
  final ValueChanged<int> onChoose;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    return TextFieldTapRegion(
      child: ExcludeFocus(
        child: Semantics(
          container: true,
          liveRegion: true,
          label:
              '${suggestions.length} '
              '${suggestions.length == 1 ? 'note' : 'notes'} to link',
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.chrome,
              border: Border(top: BorderSide(color: colors.border)),
            ),
            child: SizedBox(
              height: density.controlHeight + Space.s,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                children: <Widget>[
                  for (final (int i, TitleMatch match) in suggestions.indexed)
                    TextButton(
                      onPressed: () => onChoose(i),
                      child: Semantics(
                        label: '${match.title} in ${_folderOf(match.note)}',
                        excludeSemantics: true,
                        child: _MatchedTitle(match: match),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A title with its matched parts in bold, not color alone.
class _MatchedTitle extends StatelessWidget {
  const _MatchedTitle({required this.match});

  final TitleMatch match;

  @override
  Widget build(BuildContext context) {
    final String title = match.title;
    final List<InlineSpan> spans = <InlineSpan>[];
    int at = 0;
    for (final (int start, int end) in match.ranges) {
      if (start > at) {
        spans.add(TextSpan(text: title.substring(at, start)));
      }
      spans.add(
        TextSpan(
          text: title.substring(start, end),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      );
      at = end;
    }
    if (at < title.length) {
      spans.add(TextSpan(text: title.substring(at)));
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
