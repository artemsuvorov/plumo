import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import 'command.dart';

/// Opens the command palette over the app and returns the command the
/// user chose, or null. The caller runs it once the palette is gone, so
/// focus is back where the command expects it.
///
/// The palette is a floating card near the top: a field to type in and
/// the matching commands with their shortcuts. Up and Down move the
/// highlight, Enter chooses, Escape or a click outside closes it.
Future<Command?> showCommandPalette(
  BuildContext context, {
  required List<Command> commands,
}) => showDialog<Command>(
  context: context,
  barrierColor: Colors.transparent,
  builder: (BuildContext context) => _CommandPalette(commands: commands),
);

class _CommandPalette extends StatefulWidget {
  const _CommandPalette({required this.commands});

  final List<Command> commands;

  @override
  State<_CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<_CommandPalette> {
  final TextEditingController _query = TextEditingController();
  final ScrollController _scroll = ScrollController();
  late List<Command> _matches = matchCommands(widget.commands, '');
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
    _matches = matchCommands(widget.commands, query);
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

  void _choose(Command command) => Navigator.of(context).pop(command);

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
                      decoration: const InputDecoration(
                        hintText: 'Type a command',
                      ),
                      onChanged: _onQuery,
                      onSubmitted: (_) {
                        if (_matches.isNotEmpty) {
                          _choose(_matches[_highlighted]);
                        }
                      },
                    ),
                  ),
                  Divider(height: Strokes.hairline, color: colors.border),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: _listHeight),
                    child: _matches.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(Space.l),
                            child: Text(
                              'No matching command',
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
                                _PaletteRow(
                                  command: _matches[index],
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

class _PaletteRow extends StatelessWidget {
  const _PaletteRow({
    required this.command,
    required this.highlighted,
    required this.onTap,
    required this.onHover,
  });

  final Command command;
  final bool highlighted;
  final VoidCallback onTap;
  final VoidCallback onHover;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final TextStyle body = PlumoTypography.of(context).body;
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
                  child: command.icon == null
                      ? null
                      : Icon(
                          command.icon,
                          size: density.iconSize,
                          color: colors.textMuted,
                        ),
                ),
                const SizedBox(width: Space.s),
                Expanded(
                  child: Text(
                    command.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: body.copyWith(color: colors.text),
                  ),
                ),
                if (command.shortcutText.isNotEmpty)
                  Text(
                    command.shortcutText,
                    style: body.copyWith(color: colors.textMuted),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
