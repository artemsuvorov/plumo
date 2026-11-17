import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Candidate B: a two-way split written for Plumo. Nest it for more.
///
/// The divider is a focusable control: drag it, or focus it and use the
/// arrow keys. It is exposed to accessibility as a slider. [ratio] is the
/// share of the first child, which is all a layout file needs to store.
class CustomSplit extends StatefulWidget {
  const CustomSplit({
    super.key,
    required this.axis,
    required this.first,
    required this.second,
    this.initialRatio = 0.5,
    this.minExtent = 120,
    this.onRatioChanged,
    this.dividerLabel = 'Resize panes',
  });

  final Axis axis;
  final Widget first;
  final Widget second;
  final double initialRatio;

  /// The smallest size either side may get, in logical pixels.
  final double minExtent;
  final ValueChanged<double>? onRatioChanged;
  final String dividerLabel;

  @override
  State<CustomSplit> createState() => CustomSplitState();
}

class CustomSplitState extends State<CustomSplit> {
  late double _ratio = widget.initialRatio;
  double _extent = 0;
  bool _active = false;

  static const double dividerThickness = 6;
  static const double keyStep = 16;

  double get ratio => _ratio;

  void _resizeBy(double delta) {
    final double usable = _extent - dividerThickness;
    if (usable <= 0) {
      return;
    }
    final double min = (widget.minExtent / usable).clamp(0.0, 0.5);
    setState(() {
      _ratio = (_ratio + delta / usable).clamp(min, 1 - min);
    });
    widget.onRatioChanged?.call(_ratio);
  }

  @override
  Widget build(BuildContext context) {
    final bool horizontal = widget.axis == Axis.horizontal;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        _extent = horizontal ? constraints.maxWidth : constraints.maxHeight;
        final double usable = (_extent - dividerThickness).clamp(
          0,
          double.infinity,
        );
        final double firstSize = usable * _ratio;
        final Widget divider = Semantics(
          label: widget.dividerLabel,
          slider: true,
          value: '${(_ratio * 100).round()}%',
          child: FocusableActionDetector(
            mouseCursor: horizontal
                ? SystemMouseCursors.resizeColumn
                : SystemMouseCursors.resizeRow,
            onShowFocusHighlight: (bool on) => setState(() => _active = on),
            shortcuts: <ShortcutActivator, Intent>{
              SingleActivator(
                horizontal
                    ? LogicalKeyboardKey.arrowLeft
                    : LogicalKeyboardKey.arrowUp,
              ): const _ResizeIntent(
                -1,
              ),
              SingleActivator(
                horizontal
                    ? LogicalKeyboardKey.arrowRight
                    : LogicalKeyboardKey.arrowDown,
              ): const _ResizeIntent(
                1,
              ),
            },
            actions: <Type, Action<Intent>>{
              _ResizeIntent: CallbackAction<_ResizeIntent>(
                onInvoke: (_ResizeIntent i) => _resizeBy(i.direction * keyStep),
              ),
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: horizontal
                  ? (DragUpdateDetails d) => _resizeBy(d.delta.dx)
                  : null,
              onVerticalDragUpdate: horizontal
                  ? null
                  : (DragUpdateDetails d) => _resizeBy(d.delta.dy),
              child: SizedBox(
                width: horizontal ? dividerThickness : null,
                height: horizontal ? null : dividerThickness,
                child: ColoredBox(
                  color: _active
                      ? const Color(0xFF6A4BC4)
                      : const Color(0xFFE4E4E0),
                ),
              ),
            ),
          ),
        );
        final List<Widget> children = <Widget>[
          SizedBox(
            width: horizontal ? firstSize : null,
            height: horizontal ? null : firstSize,
            child: widget.first,
          ),
          divider,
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

class _ResizeIntent extends Intent {
  const _ResizeIntent(this.direction);
  final int direction;
}
