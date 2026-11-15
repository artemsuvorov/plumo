/// Spike, D-14 option 1: the framework's text field with a controller that
/// styles Markdown ranges. It never adds, removes, or reorders a character:
/// the spans always concatenate to exactly [text].
library;

import 'package:material_ui/material_ui.dart';

class StyledMarkdownController extends TextEditingController {
  StyledMarkdownController({super.text, this.styleWindow});

  /// When set, only this many lines around the caret are styled; the rest is
  /// emitted as two plain spans. An experiment for large notes.
  final int? styleWindow;

  static final RegExp _inline = RegExp(
    r'(`[^`\n]+`)' // 1 code
    r'|(\*\*[^*\n]+\*\*)' // 2 strong
    r'|(~~[^~\n]+~~)' // 3 strike
    r'|((?<![\w*])[_*][^_*\n]+[_*](?![\w*]))' // 4 emphasis
    r'|(\[\[[^\]\n]+\]\])' // 5 wiki link
    r'|(\[[^\]\n]+\]\([^)\n]*\))', // 6 link
  );
  static final RegExp _heading = RegExp(r'^(#{1,6})(\s+)(.*)$');
  static final RegExp _marker = RegExp(
    r'^(\s*)([-*+]|\d+[.)])(\s+\[[ xX]\])?\s',
  );

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final ThemeData theme = Theme.of(context);
    final TextStyle faint = TextStyle(color: theme.hintColor);
    final TextStyle accent = TextStyle(color: theme.colorScheme.primary);
    final int caretLine = _lineOf(selection.baseOffset);

    final List<InlineSpan> out = <InlineSpan>[];
    final List<String> lines = text.split('\n');
    bool inFence = false;
    int first = 0;
    int last = lines.length;
    final int? window = styleWindow;
    if (window != null && lines.length > window * 2) {
      first = (caretLine - window).clamp(0, lines.length);
      last = (caretLine + window).clamp(0, lines.length);
      for (int n = first; n > 0 && n > first - 50; n--) {
        // Do not start inside a code fence.
        if (lines[n].trimLeft().startsWith('```')) first = n;
      }
      if (first > 0) {
        out.add(TextSpan(text: '${lines.sublist(0, first).join('\n')}\n'));
      }
    }
    for (int n = first; n < last; n++) {
      final String line = lines[n];
      final String end = n == lines.length - 1 ? '' : '\n';
      // Markers are dimmed everywhere; a real Live Preview would collapse
      // them away from the caret line. Dimming keeps offsets 1:1.
      final TextStyle marker = n == caretLine
          ? faint
          : faint.copyWith(color: theme.hintColor.withValues(alpha: 0.35));

      if (line.trimLeft().startsWith('```')) {
        inFence = !inFence;
        out.add(TextSpan(text: line + end, style: marker));
        continue;
      }
      if (inFence) {
        out.add(
          TextSpan(
            text: line + end,
            style: const TextStyle(fontFamily: 'monospace'),
          ),
        );
        continue;
      }
      final RegExpMatch? h = _heading.firstMatch(line);
      if (h != null) {
        final double size = <double>[28, 22, 18, 16, 16, 16][h[1]!.length - 1];
        out.add(TextSpan(text: h[1]! + h[2]!, style: marker));
        out.add(
          TextSpan(
            style: TextStyle(fontSize: size, fontWeight: FontWeight.w700),
            children: _inlineSpans(h[3]!, marker, accent),
          ),
        );
        out.add(TextSpan(text: end));
        continue;
      }
      final RegExpMatch? m = _marker.firstMatch(line);
      if (m != null) {
        out.add(TextSpan(text: m[0], style: marker));
        out.addAll(_inlineSpans(line.substring(m.end), marker, accent));
      } else {
        out.addAll(_inlineSpans(line, marker, accent));
      }
      out.add(TextSpan(text: end));
    }
    if (last < lines.length) {
      out.add(TextSpan(text: lines.sublist(last).join('\n')));
    }
    return TextSpan(style: style, children: out);
  }

  int _lineOf(int offset) {
    if (offset < 0) return -1;
    return '\n'
        .allMatches(text.substring(0, offset.clamp(0, text.length)))
        .length;
  }

  List<InlineSpan> _inlineSpans(
    String line,
    TextStyle marker,
    TextStyle accent,
  ) {
    final List<InlineSpan> out = <InlineSpan>[];
    int at = 0;
    void wrapped(String s, int width, TextStyle inner) {
      out.add(TextSpan(text: s.substring(0, width), style: marker));
      out.add(
        TextSpan(text: s.substring(width, s.length - width), style: inner),
      );
      out.add(TextSpan(text: s.substring(s.length - width), style: marker));
    }

    for (final RegExpMatch m in _inline.allMatches(line)) {
      if (m.start > at) out.add(TextSpan(text: line.substring(at, m.start)));
      final String s = m[0]!;
      if (m[1] != null) {
        wrapped(s, 1, const TextStyle(fontFamily: 'monospace'));
      } else if (m[2] != null) {
        wrapped(s, 2, const TextStyle(fontWeight: FontWeight.bold));
      } else if (m[3] != null) {
        wrapped(s, 2, const TextStyle(decoration: TextDecoration.lineThrough));
      } else if (m[4] != null) {
        wrapped(s, 1, const TextStyle(fontStyle: FontStyle.italic));
      } else if (m[5] != null) {
        wrapped(s, 2, accent);
      } else {
        final int close = s.indexOf('](');
        out.add(TextSpan(text: '[', style: marker));
        out.add(TextSpan(text: s.substring(1, close), style: accent));
        out.add(TextSpan(text: s.substring(close), style: marker));
      }
      at = m.end;
    }
    if (at < line.length) out.add(TextSpan(text: line.substring(at)));
    return out;
  }
}
