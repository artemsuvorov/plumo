import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'plumo_colors.dart';
import 'plumo_metrics.dart';

/// Two panes side by side ([Axis.horizontal]) or one above the other, with
/// a divider between them (ADR-010). More panes are nested splits.
///
/// The parent owns [ratio], the first pane's share; [onRatioChanged]
/// reports a new one while the divider is dragged or moved with the arrow
/// keys. The divider is a hairline with a wider grab area, shows the accent
/// on hover and focus, and is a slider for accessibility. Each pane keeps
/// at least [minExtent] logical pixels while there is room for both.
class SplitView extends StatefulWidget {
  const SplitView({
    super.key,
    required this.axis,
    required this.ratio,
    required this.onRatioChanged,
    required this.first,
    required this.second,
    this.minExtent = defaultMinExtent,
    this.label = 'Resize panes',
  });

  final Axis axis;
  final double ratio;
  final ValueChanged<double> onRatioChanged;
  final Widget first;
  final Widget second;
  final double minExtent;

  /// What a screen reader calls the divider.
  final String label;

  /// The smallest a pane gets, by default.
  static const double defaultMinExtent = 160;

  /// The grab area of the divider; the line itself is a hairline.
  static const double dividerExtent = Space.xs + Strokes.hairline;

  /// How far one arrow key moves the divider.
  static const double keyStep = Space.l;

  @override
  State<SplitView> createState() => _SplitViewState();
}

class _SplitViewState extends State<SplitView> {
  /// The ratio last reported. Several moves between two frames (key
  /// repeat, fast drags) add up from here instead of each starting again
  /// from the ratio of the last build.
  double _latest = 0.5;

  @override
  Widget build(BuildContext context) {
    final bool horizontal = widget.axis == Axis.horizontal;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double extent = horizontal
            ? constraints.maxWidth
            : constraints.maxHeight;
        final double usable = (extent - SplitView.dividerExtent).clamp(
          0,
          double.infinity,
        );
        final double min = usable <= 0
            ? 0
            : (widget.minExtent / usable).clamp(0.0, 0.5);
        final double shown = widget.ratio.clamp(min, 1 - min);
        _latest = shown;

        void moveBy(double pixels) {
          if (usable <= 0) {
            return;
          }
          _latest = (_latest + pixels / usable).clamp(min, 1 - min);
          widget.onRatioChanged(_latest);
        }

        final double firstSize = usable * shown;
        final List<Widget> children = <Widget>[
          SizedBox(
            width: horizontal ? firstSize : null,
            height: horizontal ? null : firstSize,
            child: widget.first,
          ),
          _Divider(
            axis: widget.axis,
            label: widget.label,
            value: shown,
            step: usable <= 0 ? 0 : SplitView.keyStep / usable,
            onMove: moveBy,
          ),
          Expanded(child: widget.second),
        ];
        return horizontal
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              );
      },
    );
  }
}

class _Divider extends StatefulWidget {
  const _Divider({
    required this.axis,
    required this.label,
    required this.value,
    required this.step,
    required this.onMove,
  });

  final Axis axis;
  final String label;
  final double value;

  /// The share one arrow key moves, for announcing the next value.
  final double step;
  final ValueChanged<double> onMove;

  @override
  State<_Divider> createState() => _DividerState();
}

class _DividerState extends State<_Divider> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final bool horizontal = widget.axis == Axis.horizontal;
    final bool active = _hovered || _focused;
    final double line = active ? Strokes.focus : Strokes.hairline;
    return Semantics(
      label: widget.label,
      slider: true,
      value: _percent(widget.value),
      increasedValue: _percent(widget.value + widget.step),
      decreasedValue: _percent(widget.value - widget.step),
      onIncrease: () => widget.onMove(SplitView.keyStep),
      onDecrease: () => widget.onMove(-SplitView.keyStep),
      child: FocusableActionDetector(
        mouseCursor: horizontal
            ? SystemMouseCursors.resizeColumn
            : SystemMouseCursors.resizeRow,
        onShowHoverHighlight: (bool on) => setState(() => _hovered = on),
        onShowFocusHighlight: (bool on) => setState(() => _focused = on),
        shortcuts: <ShortcutActivator, Intent>{
          SingleActivator(
            horizontal
                ? LogicalKeyboardKey.arrowLeft
                : LogicalKeyboardKey.arrowUp,
          ): const _MoveIntent(
            -1,
          ),
          SingleActivator(
            horizontal
                ? LogicalKeyboardKey.arrowRight
                : LogicalKeyboardKey.arrowDown,
          ): const _MoveIntent(
            1,
          ),
        },
        actions: <Type, Action<Intent>>{
          _MoveIntent: CallbackAction<_MoveIntent>(
            onInvoke: (_MoveIntent intent) =>
                widget.onMove(intent.direction * SplitView.keyStep),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: horizontal
              ? (DragUpdateDetails d) => widget.onMove(d.delta.dx)
              : null,
          onVerticalDragUpdate: horizontal
              ? null
              : (DragUpdateDetails d) => widget.onMove(d.delta.dy),
          child: SizedBox(
            width: horizontal ? SplitView.dividerExtent : null,
            height: horizontal ? null : SplitView.dividerExtent,
            child: Center(
              child: Container(
                width: horizontal ? line : null,
                height: horizontal ? null : line,
                color: active ? colors.accent : colors.border,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _percent(double share) => '${(share.clamp(0.0, 1.0) * 100).round()}%';

class _MoveIntent extends Intent {
  const _MoveIntent(this.direction);

  final int direction;
}
