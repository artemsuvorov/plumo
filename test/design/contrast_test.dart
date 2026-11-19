import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';

/// WCAG 2.x contrast ratio between two opaque colors.
double contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  final double lighter = la > lb ? la : lb;
  final double darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  const double textAA = 4.5;
  const double nonTextAA = 3;

  for (final (String name, PlumoColors c) in <(String, PlumoColors)>[
    ('light', PlumoColors.light),
    ('dark', PlumoColors.dark),
  ]) {
    group('$name theme meets WCAG AA', () {
      final Map<String, Color> backgrounds = <String, Color>{
        'canvas': c.canvas,
        'chrome': c.chrome,
        'raised': c.raised,
        'hover': c.hover,
        'selected': c.selected,
      };

      void expectContrast(String what, Color fg, Color bg, double minimum) {
        final double ratio = contrast(fg, bg);
        expect(
          ratio,
          greaterThanOrEqualTo(minimum),
          reason: '$what: ${ratio.toStringAsFixed(2)} < $minimum',
        );
      }

      test('body and secondary text on every background', () {
        for (final MapEntry<String, Color> bg in backgrounds.entries) {
          expectContrast('text on ${bg.key}', c.text, bg.value, textAA);
          expectContrast(
            'textMuted on ${bg.key}',
            c.textMuted,
            bg.value,
            textAA,
          );
        }
        expectContrast('code', c.text, c.codeBackground, textAA);
        expectContrast('muted on code', c.textMuted, c.codeBackground, textAA);
        expectContrast('text on a find match', c.text, c.findMatch, textAA);
        expectContrast(
          'text on the current find',
          c.text,
          c.findCurrent,
          textAA,
        );
      });

      test('links and status words on surfaces that show them', () {
        for (final String bg in <String>['canvas', 'chrome', 'raised']) {
          final Color background = backgrounds[bg]!;
          expectContrast('accent on $bg', c.accent, background, textAA);
          expectContrast('danger on $bg', c.danger, background, textAA);
          expectContrast('warning on $bg', c.warning, background, textAA);
          expectContrast('success on $bg', c.success, background, textAA);
        }
      });

      test('filled and inverted controls', () {
        expectContrast('onAccent on accent', c.onAccent, c.accent, textAA);
        expectContrast('tooltip and snack bar', c.canvas, c.text, textAA);
      });

      test('control outlines and the focus ring', () {
        for (final MapEntry<String, Color> bg in backgrounds.entries) {
          if (bg.key == 'selected') {
            continue;
          }
          expectContrast(
            'controlBorder on ${bg.key}',
            c.controlBorder,
            bg.value,
            nonTextAA,
          );
          expectContrast(
            'focus ring on ${bg.key}',
            c.accent,
            bg.value,
            nonTextAA,
          );
        }
      });
    });
  }
}
