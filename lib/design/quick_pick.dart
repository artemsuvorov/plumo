import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'plumo_colors.dart';
import 'plumo_metrics.dart';
import 'plumo_typography.dart';

/// One row of a quick pick: what it stands for, its label, and optionally
/// an icon, a muted detail at the end (a shortcut, a folder), and the
/// parts of the label to emphasize because they matched.
final class QuickPickItem<T> {
  const QuickPickItem({
    required this.value,
    required this.label,
    this.icon,
    this.detail = '',
    this.matched = const <(int, int)>[],
  });

  final T value;
  final String label;
  final IconData? icon;
  final String detail;

  /// `(start, end)` ranges of [label], in order and not overlapping.
  final List<(int, int)> matched;
}

/// A floating card near the top of the window: a field to type in and the
/// items [search] returns for what was typed. Up and Down move the
/// highlight, Enter chooses, Escape or a click outside closes it. Returns
/// the chosen value, or null. The command palette and quick open are
/// quick picks.
///
/// The card is pinned by its top edge, so the field stays put while the
/// list grows and shrinks.
Future<T?> showQuickPick<T>(
  BuildContext context, {
  required String hint,
  required List<QuickPickItem<T>> Function(String query) search,
  String nothingFound = 'Nothing matches',
  String? note,
}) => showDialog<T>(
  context: context,
  barrierColor: Colors.transparent,
  builder: (BuildContext context) => _QuickPick<T>(
    hint: hint,
    search: search,
    nothingFound: nothingFound,
    note: note,
  ),
);

class _QuickPick<T> extends StatefulWidget {
  const _QuickPick({
    required this.hint,
    required this.search,
    required this.nothingFound,
    required this.note,
  });

  final String hint;
  final List<QuickPickItem<T>> Function(String query) search;
  final String nothingFound;

  /// A muted line under the field, such as what is searched.
  final String? note;

  @override
  State<_QuickPick<T>> createState() => _QuickPickState<T>();
}

class _QuickPickState<T> extends State<_QuickPick<T>> {
  final TextEditingController _query = TextEditingController();
  final ScrollController _scroll = ScrollController();
  late List<QuickPickItem<T>> _matches = widget.search('');
  int _highlighted = 0;

  /// The widest the palette gets, and the most its list shows.
  static const double _width = 560;
  static const double _listHeight = 360;

  /// How far down the window the palette starts, as a share of its height.
  static const double _topShare = 0.12;

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onQuery(String query) => setState(() {
    _matches = widget.search(query);
    _highlighted = 0;
  });

  void _move(int by) {
    if (_matches.isEmpty) {
      return;
    }
    setState(() {
      _highlighted = (_highlighted + by) % _matches.length;
    });
    _reveal();
  }

  /// Scrolls the highlighted row into view.
  void _reveal() {
    if (!_scroll.hasClients) {
      return;
    }
    final double row = PlumoDensity.of(context).rowHeight;
    final double top = _highlighted * row;
    final double bottom = top + row;
    final ScrollPosition position = _scroll.position;
    if (top < position.pixels) {
      _scroll.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      _scroll.jumpTo(bottom - position.viewportDimension);
    }
  }

  void _choose(QuickPickItem<T> item) => Navigator.of(context).pop(item.value);

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final TextStyle body = PlumoTypography.of(context).body
        .copyWith(color: colors.text);
    // Pinned by its top edge, so the field stays put while the list
    // below it grows and shrinks with the query.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _width),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            Space.l,
            MediaQuery.sizeOf(context).height * _topShare,
            Space.l,
            Space.l,
          ),
          child: Material(
            color: colors.raised,
            elevation: Space.s,
            shadowColor: colors.shadow,
            shape: RoundedRectangleBorder(
              borderRadius: Radii.dialogRadius,
              side: BorderSide(color: colors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: CallbackShortcuts(
              bindings: <ShortcutActivator, VoidCallback>{
                const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                    _move(1),
                const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                    _move(-1),
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.all(Space.s),
                    child: TextField(
                      controller: _query,
                      autofocus: true,
                      style: body,
                      decoration: InputDecoration(hintText: widget.hint),
                      onChanged: _onQuery,
                      onSubmitted: (_) {
                        if (_matches.isNotEmpty) {
                          _choose(_matches[_highlighted]);
                        }
                      },
                    ),
                  ),
                  if (widget.note case final String note)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        Space.m,
                        0,
                        Space.m,
                        Space.s,
                      ),
                      child: Text(
                        note,
                        style: PlumoTypography.of(context).small
                            .copyWith(color: colors.textMuted),
                      ),
                    ),
                  Divider(height: Strokes.hairline, color: colors.border),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: _listHeight),
                    child: _matches.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(Space.l),
                            child: Text(
                              widget.nothingFound,
                              style: body.copyWith(color: colors.textMuted),
                            ),
                          )
                        : ListView.builder(
                            controller: _scroll,
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(
                              vertical: Space.xs,
                            ),
                            itemCount: _matches.length,
                            itemExtent: density.rowHeight,
                            itemBuilder: (BuildContext context, int index) =>
                                _QuickPickRow<T>(
                                  item: _matches[index],
                                  highlighted: index == _highlighted,
                                  onTap: () => _choose(_matches[index]),
                                  onHover: () =>
                                      setState(() => _highlighted = index),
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

class _QuickPickRow<T> extends StatelessWidget {
  const _QuickPickRow({
    required this.item,
    required this.highlighted,
    required this.onTap,
    required this.onHover,
  });

  final QuickPickItem<T> item;
  final bool highlighted;
  final VoidCallback onTap;
  final VoidCallback onHover;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final TextStyle body = PlumoTypography.of(context).body
        .copyWith(color: colors.text);
    return MouseRegion(
      onEnter: (_) => onHover(),
      child: Semantics(
        button: true,
        selected: highlighted,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: Space.xs),
            padding: const EdgeInsets.symmetric(horizontal: Space.s),
            decoration: BoxDecoration(
              color: highlighted ? colors.selected : Colors.transparent,
              borderRadius: Radii.rowRadius,
            ),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: density.iconSize,
                  child: item.icon == null
                      ? null
                      : Icon(
                          item.icon,
                          size: density.iconSize,
                          color: colors.textMuted,
                        ),
                ),
                const SizedBox(width: Space.s),
                Expanded(
                  child: MatchedText(
                    text: item.label,
                    matched: item.matched,
                    style: body,
                  ),
                ),
                // The label takes the room left; the detail sits at the
                // end and is shortened past a fixed width.
                if (item.detail.isNotEmpty) ...<Widget>[
                  const SizedBox(width: Space.l),
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: _detailMaxWidth,
                    ),
                    child: Text(
                      item.detail,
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
      ),
    );
  }
}

/// [text] on one line with its [matched] ranges in bold, as search results
/// show what matched.
class MatchedText extends StatelessWidget {
  const MatchedText({
    super.key,
    required this.text,
    required this.matched,
    required this.style,
  });

  final String text;
  final List<(int, int)> matched;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final List<TextSpan> spans = <TextSpan>[];
    int at = 0;
    for (final (int start, int end) in matched) {
      if (start > at) {
        spans.add(TextSpan(text: text.substring(at, start)));
      }
      spans.add(
        TextSpan(
          text: text.substring(start, end),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      );
      at = end;
    }
    if (at < text.length) {
      spans.add(TextSpan(text: text.substring(at)));
    }
    return Text.rich(
      TextSpan(style: style, children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// The widest a row's detail (a shortcut, a folder) gets.
const double _detailMaxWidth = 220;
