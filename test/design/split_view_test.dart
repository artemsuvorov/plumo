import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';

import '../support/plumo_test_theme.dart';

void main() {
  late double ratio;

  Future<void> pumpSplit(
    WidgetTester tester, {
    Axis axis = Axis.horizontal,
    double start = 0.5,
  }) async {
    ratio = start;
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) => SplitView(
            axis: axis,
            ratio: ratio,
            onRatioChanged: (double r) => setState(() => ratio = r),
            first: const ColoredBox(
              key: Key('first'),
              color: Colors.transparent,
            ),
            second: const ColoredBox(
              key: Key('second'),
              color: Colors.transparent,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Rect rect(WidgetTester tester, String key) =>
      tester.getRect(find.byKey(Key(key)));

  const double usable = 1000 - SplitView.dividerExtent;

  testWidgets('shares the space by the ratio, side by side or stacked', (
    tester,
  ) async {
    await pumpSplit(tester, start: 0.3);
    expect(rect(tester, 'first').width, closeTo(0.3 * usable, 1));
    expect(
      rect(tester, 'second').left,
      greaterThan(rect(tester, 'first').right),
    );

    await pumpSplit(tester, axis: Axis.vertical, start: 0.4);
    expect(
      rect(tester, 'first').height,
      closeTo(0.4 * (600 - SplitView.dividerExtent), 1),
    );
  });

  testWidgets('dragging the divider changes the ratio', (tester) async {
    await pumpSplit(tester);
    final Offset divider = Offset(
      rect(tester, 'first').right + SplitView.dividerExtent / 2,
      300,
    );

    await tester.dragFrom(divider, const Offset(100, 0), touchSlopX: 0);
    await tester.pumpAndSettle();

    expect(ratio, closeTo((0.5 * usable + 100) / usable, 0.01));
  });

  testWidgets('the arrow keys move a focused divider', (tester) async {
    await pumpSplit(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(ratio, closeTo(0.5 + SplitView.keyStep / usable, 0.001));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(ratio, closeTo(0.5 - SplitView.keyStep / usable, 0.001));
  });

  testWidgets('a pane keeps its minimum size', (tester) async {
    await pumpSplit(tester);
    final Offset divider = Offset(rect(tester, 'first').right + 2, 300);

    await tester.dragFrom(divider, const Offset(-900, 0));
    await tester.pumpAndSettle();

    expect(
      rect(tester, 'first').width,
      greaterThanOrEqualTo(SplitView.defaultMinExtent - 1),
    );
  });

  testWidgets('a saved ratio too small for the window is shown at minimum', (
    tester,
  ) async {
    await pumpSplit(tester, start: 0.01);

    expect(rect(tester, 'first').width, closeTo(SplitView.defaultMinExtent, 1));
  });

  testWidgets('the divider is a slider for accessibility', (tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await pumpSplit(tester, start: 0.4);

    expect(
      tester.getSemantics(find.bySemanticsLabel('Resize panes')),
      isSemantics(
        isSlider: true,
        value: '40%',
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );
    handle.dispose();
  });
}
