import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../domain/source_scanner.dart';
import 'markdown_view.dart';

/// How the editable text is drawn. Neither changes what is stored.
enum MarkdownStyling {
  /// The raw source in a fixed-width font, with syntax lightly colored.
  source,

  /// Formatting shown inline: heading sizes, bold, italics, code, links.
  /// Syntax markers stay in place but are faded, less so on the caret line.
  livePreview,
}

/// A text controller that styles Markdown in the framework's text field.
///
/// It only decides how existing characters look. The spans it builds always
/// add up to exactly [text]: no character is added, removed, hidden, or
/// reordered, so the caret, selection, input method, and undo behave as in
/// a plain text field, and what is typed is what is saved.
///
/// Styling a whole large note makes every keystroke slow, so beyond
/// [wholeNoteLines] only [windowLines] lines around the caret and around
/// the part scrolled into view are styled; the rest is drawn as plain text.
class MarkdownEditingController extends TextEditingController {
  MarkdownEditingController({
    super.text,
    MarkdownStyling styling = MarkdownStyling.livePreview,
    this.wholeNoteLines = 400,
    this.windowLines = 200,
  }) : // The parameter keeps its public name; the field has a setter.
       // ignore: prefer_initializing_formals
       _styling = styling;

  /// Notes of at most this many lines are styled completely.
  final int wholeNoteLines;

  /// In longer notes, how many lines are styled on each side of the caret
  /// and of the viewport.
  final int windowLines;

  MarkdownStyling _styling;
  MarkdownStyling get styling => _styling;
  set styling(MarkdownStyling value) {
    if (value != _styling) {
      _styling = value;
      notifyListeners();
    }
  }

  List<(int, int)> _found = const <(int, int)>[];
  int _current = -1;

  /// Matches of Find in note to highlight, as ranges of [text] in order,
  /// and which of them is the current one (or -1). Only how they look
  /// changes; the text and the selection are not touched.
  void showFound(List<(int, int)> ranges, {int current = -1}) {
    _found = ranges;
    _current = current;
    notifyListeners();
  }

  /// Removes the highlights of [showFound].
  void clearFound() {
    if (_found.isNotEmpty || _current >= 0) {
      showFound(const <(int, int)>[]);
    }
  }

  String? _indexedText;
  List<int> _lineStarts = const <int>[0];
  int _viewportLine = 0;

  /// Tells the controller which part of the note is on screen, as the
  /// scrolled fraction from 0 (top) to 1 (bottom), so that it is styled.
  ///
  /// The line is estimated from the fraction; with long wrapped lines the
  /// estimate can be off, which only delays styling until the caret moves.
  void scrolledTo(double fraction) {
    final int line = (fraction.clamp(0.0, 1.0) * (_lines().length - 1)).round();
    final bool windowed = _lines().length > wholeNoteLines;
    final bool movedFar = (line - _viewportLine).abs() >= windowLines ~/ 2;
    if (windowed && movedFar) {
      _viewportLine = line;
      notifyListeners();
    }
  }

  /// Offsets at which each line of [text] starts.
  List<int> _lines() {
    final String text = this.text;
    if (!identical(text, _indexedText)) {
      final List<int> starts = <int>[0];
      for (int i = 0; i < text.length; i++) {
        final int unit = text.codeUnitAt(i);
        // LF, or a CR that is not part of CRLF, ends a line.
        if (unit == 0x0A ||
            (unit == 0x0D &&
                (i + 1 == text.length || text.codeUnitAt(i + 1) != 0x0A))) {
          starts.add(i + 1);
        }
      }
      _indexedText = text;
      _lineStarts = starts;
    }
    return _lineStarts;
  }

  int _lineOf(int offset, List<int> starts) {
    int low = 0;
    int high = starts.length - 1;
    while (low < high) {
      final int mid = (low + high + 1) >> 1;
      if (starts[mid] <= offset) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// The character ranges to style, in order and not overlapping.
  List<(int, int)> _styledRanges(List<int> starts, int caretLine) {
    if (starts.length <= wholeNoteLines) {
      return <(int, int)>[(0, text.length)];
    }
    (int, int) around(int line) {
      final int first = math.max(0, line - windowLines);
      final int last = math.min(starts.length, line + windowLines + 1);
      return (
        starts[first],
        last == starts.length ? text.length : starts[last],
      );
    }

    final List<(int, int)> ranges = <(int, int)>[
      around(_viewportLine.clamp(0, starts.length - 1)),
      if (caretLine >= 0) around(caretLine),
    ]..sort(((int, int) a, (int, int) b) => a.$1.compareTo(b.$1));
    if (ranges.length == 2 && ranges[1].$1 <= ranges[0].$2) {
      return <(int, int)>[(ranges[0].$1, math.max(ranges[0].$2, ranges[1].$2))];
    }
    return ranges;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final String text = this.text;
    final MarkdownStyle look = MarkdownStyle.fromTheme(Theme.of(context));
    final List<int> starts = _lines();
    final int caret = selection.isValid ? selection.extentOffset : -1;
    final int caretLine = caret < 0 ? -1 : _lineOf(caret, starts);
    final int caretLineStart = caretLine < 0 ? -1 : starts[caretLine];
    final int caretLineEnd = caretLine < 0
        ? -1
        : (caretLine + 1 < starts.length ? starts[caretLine + 1] : text.length);

    // Segments that cover the text exactly, each with an optional style.
    final List<(int, int, TextStyle?)> segments = <(int, int, TextStyle?)>[];
    int at = 0;
    void plainUntil(int end) {
      if (end > at) {
        segments.add((at, end, null));
        at = end;
      }
    }

    for (final (int start, int end) in _styledRanges(starts, caretLine)) {
      for (final SourceSpan span in scanSource(text, start: start, end: end)) {
        plainUntil(span.start);
        final bool onCaretLine =
            span.start >= caretLineStart && span.start < caretLineEnd;
        segments.add((
          span.start,
          span.end,
          _styleFor(span, look, onCaretLine: onCaretLine),
        ));
        at = span.end;
      }
    }
    plainUntil(text.length);
    final List<(int, int, TextStyle?)> shown = _withFound(segments, context);

    final TextRange composing = value.composing;
    final bool underline =
        withComposing && value.isComposingRangeValid && !composing.isCollapsed;
    return TextSpan(
      style: style,
      children: <InlineSpan>[
        for (final (int start, int end, TextStyle? s) in shown)
          if (!underline || end <= composing.start || start >= composing.end)
            TextSpan(text: text.substring(start, end), style: s)
          else
            ..._withComposing(text, start, end, s, composing),
      ],
    );
  }

  /// [segments] split where matches of Find in note begin and end, with a
  /// background behind every match and, for the current one, a stronger
  /// background and an underline (not color alone).
  List<(int, int, TextStyle?)> _withFound(
    List<(int, int, TextStyle?)> segments,
    BuildContext context,
  ) {
    final List<(int, int)> found = _found;
    if (found.isEmpty) {
      return segments;
    }
    final PlumoColors colors = PlumoColors.of(context);
    TextStyle highlight(int index) => index == _current
        ? TextStyle(
            backgroundColor: colors.findCurrent,
            decoration: TextDecoration.underline,
          )
        : TextStyle(backgroundColor: colors.findMatch);
    final List<(int, int, TextStyle?)> out = <(int, int, TextStyle?)>[];
    int m = 0;
    for (final (int start, int end, TextStyle? style) in segments) {
      int at = start;
      while (at < end) {
        while (m < found.length && found[m].$2 <= at) {
          m++;
        }
        if (m >= found.length || found[m].$1 >= end) {
          out.add((at, end, style));
          break;
        }
        final (int matchStart, int matchEnd) = found[m];
        if (matchStart > at) {
          out.add((at, matchStart, style));
          at = matchStart;
        }
        final int to = math.min(matchEnd, end);
        out.add((at, to, style?.merge(highlight(m)) ?? highlight(m)));
        at = to;
      }
    }
    return out;
  }

  /// Splits a segment so that the part inside [composing] is underlined, as
  /// a plain text field does for text an input method is still composing.
  List<InlineSpan> _withComposing(
    String text,
    int start,
    int end,
    TextStyle? style,
    TextRange composing,
  ) {
    final int from = math.max(start, composing.start);
    final int to = math.min(end, composing.end);
    const TextStyle underlined = TextStyle(
      decoration: TextDecoration.underline,
    );
    return <InlineSpan>[
      if (from > start)
        TextSpan(text: text.substring(start, from), style: style),
      TextSpan(
        text: text.substring(from, to),
        style: style?.merge(underlined) ?? underlined,
      ),
      if (end > to) TextSpan(text: text.substring(to, end), style: style),
    ];
  }

  TextStyle? _styleFor(
    SourceSpan span,
    MarkdownStyle look, {
    required bool onCaretLine,
  }) {
    final bool live = _styling == MarkdownStyling.livePreview;
    final TextStyle? heading = span.headingLevel == 0
        ? null
        : live
        ? TextStyle(
            fontSize: look.headings[span.headingLevel - 1].fontSize,
            fontWeight: look.headings[span.headingLevel - 1].fontWeight,
            height: look.headings[span.headingLevel - 1].height,
          )
        : const TextStyle(fontWeight: FontWeight.w700);
    final TextStyle? own = switch (span.kind) {
      SourceSpanKind.marker => TextStyle(
        color: live && !onCaretLine ? look.fadedColor : look.mutedColor,
        // Markers keep the text size so that a heading's "#" does not grow.
        fontWeight: FontWeight.w400,
      ),
      SourceSpanKind.text => null,
      SourceSpanKind.strong => const TextStyle(fontWeight: FontWeight.w700),
      SourceSpanKind.emphasis => const TextStyle(fontStyle: FontStyle.italic),
      SourceSpanKind.strikethrough => const TextStyle(
        decoration: TextDecoration.lineThrough,
      ),
      SourceSpanKind.code => TextStyle(
        fontFamily: look.code.fontFamily,
        fontFamilyFallback: look.code.fontFamilyFallback,
        backgroundColor: live ? look.codeBackground : null,
      ),
      SourceSpanKind.link ||
      SourceSpanKind.tag => TextStyle(color: look.linkColor),
      // Front matter is not Markdown (ADR-019): muted and monospace in
      // Live Preview, plain in Source.
      SourceSpanKind.frontMatter =>
        live
            ? TextStyle(
                color: look.mutedColor,
                fontFamily: look.code.fontFamily,
                fontFamilyFallback: look.code.fontFamilyFallback,
              )
            : null,
    };
    if (span.kind == SourceSpanKind.marker) {
      // A marker in a heading keeps the line's height but not its weight.
      return heading == null
          ? own
          : TextStyle(
              fontSize: heading.fontSize,
              height: heading.height,
            ).merge(own);
    }
    return heading?.merge(own) ?? own;
  }
}
