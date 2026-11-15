import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/app/layout_mode.dart';

void main() {
  group('layoutModeForWidth', () {
    test('is compact below the breakpoint', () {
      expect(layoutModeForWidth(0), LayoutMode.compact);
      expect(layoutModeForWidth(wideLayoutBreakpoint - 1), LayoutMode.compact);
    });

    test('is wide at and above the breakpoint', () {
      expect(layoutModeForWidth(wideLayoutBreakpoint), LayoutMode.wide);
      expect(layoutModeForWidth(1920), LayoutMode.wide);
    });
  });
}
