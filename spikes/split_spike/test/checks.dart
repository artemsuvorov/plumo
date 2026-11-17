import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:split_spike/candidates.dart';

/// The same checks for both candidates. Run by `flutter test` on the host
/// and by `integration_test/` on Windows and Android.
void runChecks(
  String name,
  Widget Function(SavedRatios saved) build, {
  required bool expectKeyboard,
}) {
  group(name, () {
    Future<SavedRatios> show(WidgetTester tester, SavedRatios saved) async {
      tester.view.physicalSize = const Size(1000, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        // The keyboard handling every app has: Tab moves focus.
        Shortcuts(
          shortcuts: WidgetsApp.defaultShortcuts,
          child: Actions(
            actions: WidgetsApp.defaultActions,
            child: FocusScope(
              autofocus: true,
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(width: 1000, height: 600, child: build(saved)),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return saved;
    }

    Rect rectOf(WidgetTester tester, String label) =>
        tester.getRect(find.byKey(ValueKey<String>(label)));

    testWidgets('nested splits show three panes', (tester) async {
      await show(tester, SavedRatios(0.3, 0.5));
      final Rect left = rectOf(tester, 'left');
      final Rect top = rectOf(tester, 'top');
      final Rect bottom = rectOf(tester, 'bottom');
      expect(left.right, lessThanOrEqualTo(top.left));
      expect(top.bottom, lessThanOrEqualTo(bottom.top));
      expect(left.width, closeTo(0.3 * 994, 4));
    });

    testWidgets('dragging a divider resizes and reports it', (tester) async {
      final SavedRatios saved = await show(tester, SavedRatios(0.3, 0.5));
      final double before = rectOf(tester, 'left').width;
      final Offset divider = Offset(rectOf(tester, 'left').right + 3, 300);
      await tester.dragFrom(divider, const Offset(100, 0));
      await tester.pumpAndSettle();
      expect(rectOf(tester, 'left').width, closeTo(before + 100, 4));
      expect(saved.outer, closeTo((before + 100) / 994, 0.01));
    });

    testWidgets('sizes are restored from saved ratios', (tester) async {
      await show(tester, SavedRatios(0.62, 0.25));
      expect(rectOf(tester, 'left').width, closeTo(0.62 * 994, 4));
      expect(rectOf(tester, 'top').height, closeTo(0.25 * 594, 4));
    });

    testWidgets('a pane never gets smaller than its minimum', (tester) async {
      await show(tester, SavedRatios(0.3, 0.5));
      final Offset divider = Offset(rectOf(tester, 'left').right + 3, 300);
      await tester.dragFrom(divider, const Offset(-900, 0));
      await tester.pumpAndSettle();
      expect(rectOf(tester, 'left').width, greaterThanOrEqualTo(119));
    });

    testWidgets('a divider can be resized from the keyboard', (tester) async {
      await show(tester, SavedRatios(0.3, 0.5));
      final double before = rectOf(tester, 'left').width;
      // Tab to the first focusable control, the outer divider if any.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      final bool resized = rectOf(tester, 'left').width > before + 8;
      expect(resized, expectKeyboard);
    });

    testWidgets('a divider is announced to accessibility', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await show(tester, SavedRatios(0.3, 0.5));
      final bool announced = find
          .bySemanticsLabel(RegExp('^Resize'))
          .evaluate()
          .isNotEmpty;
      expect(announced, expectKeyboard);
      handle.dispose();
    });
  });
}
