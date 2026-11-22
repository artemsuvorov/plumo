import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../domain/front_matter.dart';
import '../domain/markdown_document.dart';
import '../domain/tag_name.dart';
import '../domain/wiki_link.dart';
import 'properties_view.dart';

/// A run of text that Reading shows in one piece: a heading, a paragraph,
/// a table cell, or a code or literal block. [block] is the top-level
/// block it is in; [container] is what the renderer draws it from,
/// compared by identity.
///
/// [sourceStart] is where [text] begins in the note's source, for a run
/// shown exactly as written (the properties block), so that an offset into
/// [text] plus [sourceStart] is an offset into the note. It is null where
/// the drawn text is formatted and has no such mapping.
typedef ReadingText = ({
  int block,
  Object container,
  String text,
  int? sourceStart,
});

/// The [ReadingText.block] of the properties block, which comes before
/// the note's first block.
const int propertiesBlock = -1;

/// A range of a [ReadingText]'s text to highlight, and whether it is the
/// current match of Find in note.
typedef FoundRange = ({int start, int end, bool current});

/// The ranges to highlight in a [ReadingText.container], in order.
typedef FoundRanges = List<FoundRange> Function(Object container);

/// Every run of text of [document] as [MarkdownView] shows it, in reading
/// order: what Find in note searches in Reading.
List<ReadingText> readingTexts(MarkdownDocument document) {
  final List<ReadingText> out = <ReadingText>[];
  void add(int block, Object container, String text) => out.add((
    block: block,
    container: container,
    text: text,
    sourceStart: null,
  ));
  void visit(int index, MarkdownBlock block) {
    switch (block) {
      case HeadingBlock(:final List<MarkdownInline> inlines):
      case ParagraphBlock(:final List<MarkdownInline> inlines):
        add(index, inlines, readingTextOf(inlines));
      case CodeBlock(:final String text):
      case LiteralBlock(:final String text):
        add(index, block, text);
      case QuoteBlock(:final List<MarkdownBlock> children):
        for (final MarkdownBlock child in children) {
          visit(index, child);
        }
      case ListBlock(:final List<ListItem> items):
        for (final ListItem item in items) {
          for (final MarkdownBlock child in item.children) {
            visit(index, child);
          }
        }
      case TableBlock(:final header, :final rows):
        for (final List<List<MarkdownInline>> row
            in <List<List<MarkdownInline>>>[header, ...rows]) {
          for (final List<MarkdownInline> cell in row) {
            add(index, cell, readingTextOf(cell));
          }
        }
      case RuleBlock():
        break;
    }
  }

  // The properties block shows its content as written: Find searches it,
  // and its matches map to source offsets (ADR-019, section 9). Tag chips
  // and problem notes repeat or describe that content, so they are not
  // searched; a tag would otherwise be found twice.
  final FrontMatter? frontMatter = document.frontMatter;
  if (frontMatter != null) {
    final String shown = PropertiesView.shownContent(frontMatter);
    if (shown.isNotEmpty) {
      out.add((
        block: propertiesBlock,
        container: frontMatter,
        text: shown,
        sourceStart: frontMatter.block.contentStart,
      ));
    }
  }
  for (final (int index, MarkdownBlock block) in document.blocks.indexed) {
    visit(index, block);
  }
  return out;
}

/// The text Reading shows for [inlines]: the same text the renderer puts
/// in its spans, so that offsets into it are offsets into what is drawn.
String readingTextOf(List<MarkdownInline> inlines) {
  final StringBuffer out = StringBuffer();
  void visit(List<MarkdownInline> nodes) {
    for (final MarkdownInline node in nodes) {
      switch (node) {
        case TextInline(:final String text):
        case CodeInline(:final String text):
          out.write(text);
        case StyledInline(:final List<MarkdownInline> children):
        case LinkInline(:final List<MarkdownInline> children):
          visit(children);
        case ImageInline(:final String alt):
          out.write(_imageText(alt));
        case WikiLinkInline(:final WikiLinkParts parts):
          out.write(parts.text);
        case TagInline(:final Tag tag):
          out.write('#${tag.name}');
        case LineBreakInline():
          out.write('\n');
      }
    }
  }

  visit(inlines);
  return out.toString();
}

String _imageText(String alt) => alt.isEmpty ? '[image]' : '[image: $alt]';

/// [spans] with the [ranges] of their text highlighted: a background behind
/// every match and, for the current one, a stronger background and an
/// underline (not color alone). Links keep their taps and screen-reader
/// labels.
List<InlineSpan> highlightFound(
  List<InlineSpan> spans,
  List<FoundRange> ranges,
  PlumoColors colors,
) {
  int offset = 0;
  int first = 0;
  TextStyle look(bool current) => current
      ? TextStyle(
          backgroundColor: colors.findCurrent,
          decoration: TextDecoration.underline,
        )
      : TextStyle(backgroundColor: colors.findMatch);

  InlineSpan visit(InlineSpan span) {
    if (span is! TextSpan) {
      return span;
    }
    final String? text = span.text;
    List<InlineSpan>? pieces;
    if (text != null && text.isNotEmpty) {
      final int start = offset;
      final int end = start + text.length;
      offset = end;
      while (first < ranges.length && ranges[first].end <= start) {
        first++;
      }
      TextSpan piece(int from, int to, TextStyle? style) => TextSpan(
        text: text.substring(from - start, to - start),
        style: style,
        recognizer: span.recognizer,
        mouseCursor: span.mouseCursor,
        // The whole label once, so a link is still heard as one.
        semanticsLabel: span.semanticsLabel == null
            ? null
            : (from == start ? span.semanticsLabel : ''),
      );
      final List<InlineSpan> out = <InlineSpan>[];
      int at = start;
      int k = first;
      while (at < end) {
        if (k >= ranges.length || ranges[k].start >= end) {
          out.add(piece(at, end, null));
          break;
        }
        final FoundRange range = ranges[k];
        if (range.start > at) {
          out.add(piece(at, range.start, null));
          at = range.start;
        }
        final int to = math.min(range.end, end);
        out.add(piece(at, to, look(range.current)));
        at = to;
        k++;
      }
      if (out.length > 1 || (out.single as TextSpan).style != null) {
        pieces = out;
      }
    }
    final List<InlineSpan>? children = span.children?.map(visit).toList();
    if (pieces == null) {
      return children == null
          ? span
          : TextSpan(
              text: span.text,
              style: span.style,
              recognizer: span.recognizer,
              mouseCursor: span.mouseCursor,
              semanticsLabel: span.semanticsLabel,
              children: children,
            );
    }
    return TextSpan(
      style: span.style,
      children: <InlineSpan>[...pieces, ...?children],
    );
  }

  return <InlineSpan>[for (final InlineSpan span in spans) visit(span)];
}

/// Every visual choice of the Markdown renderer, in one place.
///
/// The block and inline widgets below read only this, and it is built from
/// the design tokens, so restyling Markdown means changing the tokens or
/// [MarkdownStyle.fromTheme], not the renderer.
@immutable
final class MarkdownStyle {
  const MarkdownStyle({
    required this.body,
    required this.headings,
    required this.code,
    required this.linkColor,
    required this.mutedColor,
    required this.fadedColor,
    required this.ruleColor,
    required this.codeBackground,
    this.paragraphSpacing = Space.m,
    this.headingSpaceAbove = Space.xl + Space.xs,
    this.headingSpaceBelow = Space.s,
    this.listItemSpacing = Space.xs,
    this.maxWidth = documentMeasure,
    this.pagePadding = Space.xl,
  });

  /// The document styles of the design tokens attached to [theme].
  factory MarkdownStyle.fromTheme(ThemeData theme) {
    final PlumoColors colors = theme.extension<PlumoColors>()!;
    final PlumoTypography type = theme.extension<PlumoTypography>()!;
    final TextStyle body = type.docBody.copyWith(color: colors.text);
    return MarkdownStyle(
      body: body,
      headings: <TextStyle>[
        for (final (int index, TextStyle heading) in type.docHeadings.indexed)
          heading.copyWith(color: index < 4 ? colors.text : colors.textMuted),
      ],
      code: type.code.copyWith(color: colors.text),
      linkColor: colors.accent,
      mutedColor: colors.textMuted,
      fadedColor: colors.textFaint,
      ruleColor: colors.border,
      codeBackground: colors.codeBackground,
    );
  }

  final TextStyle body;

  /// Styles for heading levels 1 to 6.
  final List<TextStyle> headings;
  final TextStyle code;
  final Color linkColor;

  /// Quotes, list markers, and syntax markers near the caret.
  final Color mutedColor;

  /// Syntax markers away from the caret in Live Preview.
  final Color fadedColor;
  final Color ruleColor;
  final Color codeBackground;

  /// Space after a paragraph and most other blocks.
  final double paragraphSpacing;

  /// Space above a heading that is not the first block.
  final double headingSpaceAbove;

  /// Space between a heading and what follows it.
  final double headingSpaceBelow;

  /// Space between the items of a list.
  final double listItemSpacing;

  /// The widest a line of text may be, for readability (the measure).
  final double maxWidth;

  /// Space around the document inside its pane; the least side margin.
  final double pagePadding;

  /// Width kept for a bullet or number in front of a list item.
  double get listIndent => (body.fontSize ?? Space.l) * 1.75;

  /// Horizontal padding that centers a column of [maxWidth] in a pane
  /// [width] wide, never less than [pagePadding].
  double sideInset(double width) =>
      math.max(pagePadding, (width - maxWidth) / 2);
}

/// Where a wiki link leads, as far as its look is concerned. The view does
/// not resolve links; whoever shows it says, through
/// [MarkdownView.wikiLinkState].
enum WikiLinkState {
  /// One note: drawn as a link.
  resolved,

  /// Several notes: a dotted underline, and a screen reader hears it.
  ambiguous,

  /// No note (or none it could be): muted with a dashed underline.
  unresolved,
}

/// A wiki link was tapped at [position] (global coordinates, for a menu).
typedef WikiLinkTap = void Function(WikiLinkParts link, Offset position);

/// A tapped tag: an inline `#tag` or a tag of the properties block.
typedef TagTap = void Function(Tag tag);

/// Shows a parsed note, read-only. Text is selectable and blocks are built
/// only as they scroll into view.
///
/// It draws exactly what [document] says and reads nothing else, so it
/// cannot change a note. A tapped link is reported through [onOpenLink] with
/// its destination as written, a tapped wiki link through [onOpenWikiLink],
/// a tapped tag through [onOpenTag]; this widget never opens anything
/// itself.
///
/// Front matter is not Markdown (ADR-019): it shows first, as a muted
/// properties block with its tags, its text as written, and anything that
/// could not be read.
class MarkdownView extends StatelessWidget {
  const MarkdownView({
    super.key,
    required this.document,
    this.onOpenLink,
    this.onOpenWikiLink,
    this.onOpenTag,
    this.wikiLinkState,
    this.scrollController,
    this.revealBlock,
    this.revealKey,
    this.found,
    this.style,
  });

  final MarkdownDocument document;
  final ValueChanged<String>? onOpenLink;
  final WikiLinkTap? onOpenWikiLink;
  final TagTap? onOpenTag;

  /// How each wiki link looks; all look resolved without it.
  final WikiLinkState Function(WikiLinkParts link)? wikiLinkState;
  final ScrollController? scrollController;

  /// The top-level block that carries [revealKey] once built, so that its
  /// owner can scroll it into view (a heading a link leads to).
  final int? revealBlock;
  final GlobalKey? revealKey;

  /// Matches of Find in note to highlight, by [ReadingText.container].
  final FoundRanges? found;

  /// Defaults to [MarkdownStyle.fromTheme].
  final MarkdownStyle? style;

  @override
  Widget build(BuildContext context) {
    final MarkdownStyle style =
        this.style ?? MarkdownStyle.fromTheme(Theme.of(context));
    final FrontMatter? frontMatter = document.frontMatter;
    final bool showProperties =
        frontMatter != null && PropertiesView.hasContent(frontMatter);
    final int first = showProperties ? 1 : 0;
    if (document.blocks.isEmpty && !showProperties) {
      return Center(
        child: Text(
          'This note is empty.',
          style: style.body.copyWith(color: style.mutedColor),
        ),
      );
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // The page scrolls across its whole width; the text keeps to a
        // centered column and every block starts at its left edge.
        final double inset = style.sideInset(constraints.maxWidth);
        return SelectionArea(
          child: ListView.builder(
            controller: scrollController,
            padding: EdgeInsets.symmetric(
              horizontal: inset,
              vertical: style.pagePadding,
            ),
            itemCount: first + document.blocks.length,
            itemBuilder: (BuildContext context, int index) => index < first
                ? KeyedSubtree(
                    key: revealBlock == propertiesBlock ? revealKey : null,
                    child: PropertiesView(
                      frontMatter: frontMatter!,
                      style: style,
                      onOpenTag: onOpenTag,
                      found: found,
                    ),
                  )
                : KeyedSubtree(
                    key: index - first == revealBlock ? revealKey : null,
                    child: _BlockView(
                      block: document.blocks[index - first],
                      style: style,
                      taps: (
                        web: onOpenLink,
                        wiki: onOpenWikiLink,
                        tag: onOpenTag,
                        state: wikiLinkState,
                      ),
                      found: found,
                      isFirst: index == 0,
                      spaceBelow: style.paragraphSpacing,
                    ),
                  ),
          ),
        );
      },
    );
  }
}

/// Who hears about tapped links.
typedef _Taps = ({
  ValueChanged<String>? web,
  WikiLinkTap? wiki,
  TagTap? tag,
  WikiLinkState Function(WikiLinkParts link)? state,
});

class _BlockView extends StatelessWidget {
  const _BlockView({
    required this.block,
    required this.style,
    required this.taps,
    required this.spaceBelow,
    this.found,
    this.isFirst = false,
  });

  final MarkdownBlock block;
  final MarkdownStyle style;
  final _Taps taps;
  final FoundRanges? found;

  /// Space after this block, chosen by its container.
  final double spaceBelow;
  final bool isFirst;

  Widget _text(List<MarkdownInline> inlines, TextStyle textStyle) =>
      _InlineText(
        inlines: inlines,
        textStyle: textStyle,
        style: style,
        taps: taps,
        found: found,
      );

  /// The text of a code or literal block, with its matches highlighted.
  Widget _plain(
    BuildContext context,
    String text,
    TextStyle textStyle, {
    bool softWrap = true,
  }) {
    final List<FoundRange> ranges = found?.call(block) ?? const <FoundRange>[];
    if (ranges.isEmpty) {
      return Text(text, style: textStyle, softWrap: softWrap);
    }
    return Text.rich(
      TextSpan(
        children: highlightFound(
          <InlineSpan>[TextSpan(text: text)],
          ranges,
          PlumoColors.of(context),
        ),
      ),
      style: textStyle,
      softWrap: softWrap,
    );
  }

  /// Blocks inside a quote or a list item. The last one adds no space;
  /// its container does.
  Widget _children(List<MarkdownBlock> blocks, double between) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final (int index, MarkdownBlock child) in blocks.indexed)
        _BlockView(
          block: child,
          style: style,
          taps: taps,
          found: found,
          isFirst: index == 0,
          spaceBelow: index == blocks.length - 1 ? 0 : between,
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final MarkdownBlock block = this.block;
    final Widget content = switch (block) {
      HeadingBlock() => Semantics(
        header: true,
        child: _text(block.inlines, style.headings[block.level - 1]),
      ),
      ParagraphBlock() => _text(block.inlines, style.body),
      CodeBlock() => DecoratedBox(
        decoration: BoxDecoration(
          color: style.codeBackground,
          borderRadius: Radii.menuRadius,
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.all(Space.m),
          child: _plain(context, block.text, style.code, softWrap: false),
        ),
      ),
      QuoteBlock() => Container(
        padding: const EdgeInsets.only(left: Space.m),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: style.ruleColor, width: Strokes.quote),
          ),
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: style.mutedColor),
          child: _children(block.children, style.paragraphSpacing),
        ),
      ),
      ListBlock() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final (int index, ListItem item) in block.items.indexed)
            Padding(
              padding: EdgeInsets.only(
                top: index == 0 ? 0 : style.listItemSpacing,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: style.listIndent,
                    child: _ListMarker(
                      item: item,
                      label: block.ordered ? '${block.start + index}.' : '•',
                      style: style,
                    ),
                  ),
                  Expanded(
                    child: _children(item.children, style.listItemSpacing),
                  ),
                ],
              ),
            ),
        ],
      ),
      TableBlock() => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder(
            horizontalInside: BorderSide(color: style.ruleColor),
            bottom: BorderSide(color: style.ruleColor),
          ),
          children: <TableRow>[
            for (final (int index, List<List<MarkdownInline>> row)
                in <List<List<MarkdownInline>>>[
                  block.header,
                  ...block.rows,
                ].indexed)
              TableRow(
                children: <Widget>[
                  for (final List<MarkdownInline> cell in row)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        0,
                        Space.s,
                        Space.xl,
                        Space.s,
                      ),
                      child: _text(
                        cell,
                        index == 0
                            ? style.body.copyWith(fontWeight: FontWeight.w600)
                            : style.body,
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
      RuleBlock() => Divider(color: style.ruleColor, height: Space.l),
      LiteralBlock() => _plain(context, block.text, style.body),
    };
    final bool heading = block is HeadingBlock;
    return Padding(
      padding: EdgeInsets.only(
        top: heading && !isFirst ? style.headingSpaceAbove : 0,
        bottom: heading ? style.headingSpaceBelow : spaceBelow,
      ),
      child: content,
    );
  }
}

class _ListMarker extends StatelessWidget {
  const _ListMarker({
    required this.item,
    required this.label,
    required this.style,
  });

  final ListItem item;
  final String label;
  final MarkdownStyle style;

  @override
  Widget build(BuildContext context) {
    final bool? checked = item.checked;
    if (checked == null) {
      return Text(label, style: style.body);
    }
    // A picture of the task's state. Ticking tasks is editing, which
    // Reading mode does not do.
    final double fontSize = style.body.fontSize ?? Space.l;
    return SizedBox(
      height: fontSize * (style.body.height ?? 1),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Icon(
          checked ? PlumoIcons.taskDone : PlumoIcons.taskOpen,
          size: fontSize * 1.15,
          color: checked ? style.linkColor : style.mutedColor,
          semanticLabel: checked ? 'Done' : 'Not done',
        ),
      ),
    );
  }
}

/// One run of inline content. Owns the tap recognizers of its links.
class _InlineText extends StatefulWidget {
  const _InlineText({
    required this.inlines,
    required this.textStyle,
    required this.style,
    required this.taps,
    this.found,
  });

  final List<MarkdownInline> inlines;
  final TextStyle textStyle;
  final MarkdownStyle style;
  final _Taps taps;
  final FoundRanges? found;

  @override
  State<_InlineText> createState() => _InlineTextState();
}

class _InlineTextState extends State<_InlineText> {
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];

  void _disposeRecognizers() {
    for (final TapGestureRecognizer recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  List<InlineSpan> _spans(List<MarkdownInline> inlines, String? link) {
    final MarkdownStyle style = widget.style;
    GestureRecognizer? recognizer;
    final ValueChanged<String>? openLink = widget.taps.web;
    if (link != null && openLink != null) {
      final TapGestureRecognizer tap = TapGestureRecognizer()
        ..onTap = () => openLink(link);
      _recognizers.add(tap);
      recognizer = tap;
    }
    return <InlineSpan>[
      for (final MarkdownInline node in inlines)
        switch (node) {
          TextInline() => TextSpan(text: node.text, recognizer: recognizer),
          StyledInline() => TextSpan(
            style: switch (node.style) {
              InlineStyle.emphasis => const TextStyle(
                fontStyle: FontStyle.italic,
              ),
              InlineStyle.strong => const TextStyle(
                fontWeight: FontWeight.w700,
              ),
              InlineStyle.strikethrough => const TextStyle(
                decoration: TextDecoration.lineThrough,
              ),
            },
            children: _spans(node.children, link),
          ),
          CodeInline() => TextSpan(
            text: node.text,
            recognizer: recognizer,
            style: TextStyle(
              fontFamily: style.code.fontFamily,
              fontFamilyFallback: style.code.fontFamilyFallback,
              backgroundColor: style.codeBackground,
            ),
          ),
          LinkInline() => TextSpan(
            style: TextStyle(
              color: style.linkColor,
              decoration: TextDecoration.underline,
              decorationColor: style.linkColor,
            ),
            children: _spans(node.children, node.destination),
          ),
          // Images are not loaded (M10). Their description stands in.
          ImageInline() => TextSpan(
            text: _imageText(node.alt),
            recognizer: recognizer,
            style: TextStyle(
              fontStyle: FontStyle.italic,
              color: link == null ? style.mutedColor : null,
            ),
          ),
          WikiLinkInline(:final WikiLinkParts parts) => _wikiLink(parts, link),
          TagInline(:final Tag tag) => _tag(tag, recognizer),
          LineBreakInline() => const TextSpan(text: '\n'),
        },
    ];
  }

  /// A tag is drawn in the link color without an underline, so it reads as
  /// a tag rather than a link. The parser turns a tag inside a Markdown
  /// link into that link's text, so [outer] is only ever a link's.
  InlineSpan _tag(Tag tag, GestureRecognizer? outer) {
    final TagTap? open = widget.taps.tag;
    GestureRecognizer? recognizer = outer;
    if (outer == null && open != null) {
      final TapGestureRecognizer tap = TapGestureRecognizer()
        ..onTap = () => open(tag);
      _recognizers.add(tap);
      recognizer = tap;
    }
    return TextSpan(
      text: '#${tag.name}',
      recognizer: recognizer,
      semanticsLabel: 'tag ${tag.name}',
      style: TextStyle(color: widget.style.linkColor),
    );
  }

  /// A wiki link looks like a link. Inside a Markdown link it is that
  /// link's text and is never its own link (ADR-011).
  ///
  /// Its state shows in the underline as well as the color, so it never
  /// depends on color alone, and a screen reader hears it.
  InlineSpan _wikiLink(WikiLinkParts parts, String? outerLink) {
    final MarkdownStyle style = widget.style;
    final WikiLinkTap? open = widget.taps.wiki;
    TapGestureRecognizer? tap;
    if (outerLink == null && open != null) {
      tap = TapGestureRecognizer()
        ..onTapUp = (TapUpDetails details) =>
            open(parts, details.globalPosition);
      _recognizers.add(tap);
    }
    final WikiLinkState state =
        widget.taps.state?.call(parts) ?? WikiLinkState.resolved;
    final Color color = state == WikiLinkState.unresolved
        ? style.mutedColor
        : style.linkColor;
    return TextSpan(
      text: parts.text,
      recognizer: tap,
      semanticsLabel: switch (state) {
        WikiLinkState.resolved => null,
        WikiLinkState.ambiguous => '${parts.text} (several notes)',
        WikiLinkState.unresolved => '${parts.text} (no note yet)',
      },
      style: TextStyle(
        color: color,
        decoration: TextDecoration.underline,
        decorationColor: color,
        decorationStyle: switch (state) {
          WikiLinkState.resolved => TextDecorationStyle.solid,
          WikiLinkState.ambiguous => TextDecorationStyle.dotted,
          WikiLinkState.unresolved => TextDecorationStyle.dashed,
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final List<InlineSpan> spans = _spans(widget.inlines, null);
    final List<FoundRange> ranges =
        widget.found?.call(widget.inlines) ?? const <FoundRange>[];
    return Text.rich(
      TextSpan(
        children: ranges.isEmpty
            ? spans
            : highlightFound(spans, ranges, PlumoColors.of(context)),
      ),
      style: widget.textStyle,
    );
  }
}
