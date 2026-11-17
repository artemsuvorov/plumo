import 'package:flutter/widgets.dart';
import 'package:multi_split_view/multi_split_view.dart';

import 'custom_split.dart';

/// The layout both candidates build: a left pane beside a column of a top
/// and a bottom pane. Panes are labelled for the checks.
Widget pane(String label, Color color) => ColoredBox(
  key: ValueKey<String>(label),
  color: color,
  child: Center(child: Text(label)),
);

const Color _a = Color(0xFFEDE9FB);
const Color _b = Color(0xFFE9F5EE);
const Color _c = Color(0xFFFBF1E3);

/// With flex sizing, `multi_split_view` takes `min` in flex units, not
/// pixels; a pixel minimum needs pixel sizes, which do not follow window
/// resizes. So candidate A can only keep a share of the space: 12% here,
/// about 120 px in the 1000 px test window.
const double _minFlex = 0.12;

/// What a layout file would store for the nested layout.
class SavedRatios {
  SavedRatios(this.outer, this.inner);
  double outer;
  double inner;
}

/// Candidate A: `multi_split_view` 3.6.2, nested.
class PackageLayout extends StatefulWidget {
  const PackageLayout({super.key, required this.saved});
  final SavedRatios saved;

  @override
  State<PackageLayout> createState() => _PackageLayoutState();
}

class _PackageLayoutState extends State<PackageLayout> {
  late final MultiSplitViewController outer = MultiSplitViewController(
    areas: <Area>[
      Area(
        flex: widget.saved.outer,
        min: _minFlex,
        builder: (_, _) => pane('left', _a),
      ),
      Area(
        flex: 1 - widget.saved.outer,
        min: _minFlex,
        builder: (_, _) => inner(),
      ),
    ],
  );
  late final MultiSplitViewController innerController =
      MultiSplitViewController(
        areas: <Area>[
          Area(
            flex: widget.saved.inner,
            min: _minFlex,
            builder: (_, _) => pane('top', _b),
          ),
          Area(
            flex: 1 - widget.saved.inner,
            min: _minFlex,
            builder: (_, _) => pane('bottom', _c),
          ),
        ],
      );

  void _store() {
    final List<Area> o = outer.areas;
    final List<Area> i = innerController.areas;
    widget.saved
      ..outer = o[0].flex! / (o[0].flex! + o[1].flex!)
      ..inner = i[0].flex! / (i[0].flex! + i[1].flex!);
  }

  Widget inner() => MultiSplitView(
    axis: Axis.vertical,
    controller: innerController,
    onDividerDragUpdate: (_) => _store(),
  );

  @override
  Widget build(BuildContext context) => MultiSplitViewTheme(
    data: MultiSplitViewThemeData(dividerThickness: 6),
    child: MultiSplitView(
      controller: outer,
      onDividerDragUpdate: (_) => _store(),
    ),
  );
}

/// Candidate B: the custom split, nested.
class CustomLayout extends StatelessWidget {
  const CustomLayout({super.key, required this.saved});
  final SavedRatios saved;

  @override
  Widget build(BuildContext context) => CustomSplit(
    axis: Axis.horizontal,
    initialRatio: saved.outer,
    onRatioChanged: (double r) => saved.outer = r,
    dividerLabel: 'Resize left and right',
    first: pane('left', _a),
    second: CustomSplit(
      axis: Axis.vertical,
      initialRatio: saved.inner,
      onRatioChanged: (double r) => saved.inner = r,
      dividerLabel: 'Resize top and bottom',
      first: pane('top', _b),
      second: pane('bottom', _c),
    ),
  );
}
