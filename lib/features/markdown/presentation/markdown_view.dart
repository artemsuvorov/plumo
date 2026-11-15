import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/markdown_document.dart';

/// Every visual choice of the Markdown renderer, in one place.
///
/// The block and inline widgets below read only this, so restyling Markdown
/// (M3.5) means changing how a [MarkdownStyle] is built, not the renderer.
@immutable
final class MarkdownStyle {
  const MarkdownStyle({
    required this.body,
    required this.headings,
    required this.code,
    required this.linkColor,
    required this.mutedColor,
    required this.ruleColor,
    required this.codeBackground,
    this.blockSpacing = 12,
    this.headingSpacing = 12,
    this.maxWidth = 720,
  });

  factory MarkdownStyle.fromTheme(ThemeData theme) {
    final TextTheme text = theme.textTheme;
    final TextStyle body = text.bodyLarge!.copyWith(height: 1.6);
    return MarkdownStyle(
      body: body,
      headings: <TextStyle>[
        text.headlineMedium!.copyWith(fontWeight: FontWeight.w700),
        text.headlineSmall!.copyWith(fontWeight: FontWeight.w600),
        text.titleLarge!.copyWith(fontWeight: FontWeight.w600),
        body.copyWith(fontWeight: FontWeight.w700),
        body.copyWith(fontWeight: FontWeight.w700),
        body.copyWith(
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ],
      code: body.copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: const <String>['Consolas', 'Courier New'],
        fontSize: (body.fontSize ?? 16) - 2,
        height: 1.5,
      ),
      linkColor: theme.colorScheme.primary,
      mutedColor: theme.colorScheme.onSurfaceVariant,
      ruleColor: theme.colorScheme.outlineVariant,
      codeBackground: theme.colorScheme.surfaceContainerHighest,
    );
  }

  final TextStyle body;

  /// Styles for heading levels 1 to 6.
  final List<TextStyle> headings;
  final TextStyle code;
  final Color linkColor;
  final Color mutedColor;
  final Color ruleColor;
  final Color codeBackground;
  final double blockSpacing;

  /// Extra space above a heading that is not the first block.
  final double headingSpacing;

  /// The widest a line of text may be, for readability.
  final double maxWidth;
}

/// Shows a parsed note, read-only. Text is selectable and blocks are built
/// only as they scroll into view.
///
/// It draws exactly what [document] says and reads nothing else, so it
/// cannot change a note. A tapped link is reported through [onOpenLink] with
/// its destination as written; this widget never opens anything itself.
class MarkdownView extends StatelessWidget {
  const MarkdownView({
    super.key,
    required this.document,
    this.onOpenLink,
    this.scrollController,
    this.style,
  });

  final MarkdownDocument document;
  final ValueChanged<String>? onOpenLink;
  final ScrollController? scrollController;

  /// Defaults to [MarkdownStyle.fromTheme].
  final MarkdownStyle? style;

  @override
  Widget build(BuildContext context) {
    final MarkdownStyle style =
        this.style ?? MarkdownStyle.fromTheme(Theme.of(context));
    if (document.blocks.isEmpty) {
      return Center(
        child: Text(
          'This note is empty.',
          style: style.body.copyWith(color: style.mutedColor),
        ),
      );
    }
    return SelectionArea(
      child: ListView.builder(
        controller: scrollController,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        itemCount: document.blocks.length,
        itemBuilder: (BuildContext context, int index) => Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: style.maxWidth),
            child: _BlockView(
              block: document.blocks[index],
              style: style,
              onOpenLink: onOpenLink,
              isFirst: index == 0,
            ),
          ),
        ),
      ),
    );
  }
}

class _BlockView extends StatelessWidget {
  const _BlockView({
    required this.block,
    required this.style,
    required this.onOpenLink,
    this.isFirst = false,
  });

  final MarkdownBlock block;
  final MarkdownStyle style;
  final ValueChanged<String>? onOpenLink;
  final bool isFirst;

  Widget _text(List<MarkdownInline> inlines, TextStyle textStyle) =>
      _InlineText(
        inlines: inlines,
        textStyle: textStyle,
        style: style,
        onOpenLink: onOpenLink,
      );

  Widget _children(List<MarkdownBlock> blocks) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final MarkdownBlock child in blocks)
        _BlockView(block: child, style: style, onOpenLink: onOpenLink),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final MarkdownBlock block = this.block;
    final Widget content = switch (block) {
      HeadingBlock() => Padding(
        padding: EdgeInsets.only(top: isFirst ? 0 : style.headingSpacing),
        child: Semantics(
          header: true,
          child: _text(block.inlines, style.headings[block.level - 1]),
        ),
      ),
      ParagraphBlock() => _text(block.inlines, style.body),
      CodeBlock() => Container(
        decoration: BoxDecoration(
          color: style.codeBackground,
          borderRadius: BorderRadius.circular(8),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.all(12),
          child: Text(block.text, style: style.code, softWrap: false),
        ),
      ),
      QuoteBlock() => Container(
        padding: const EdgeInsets.only(left: 12),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: style.ruleColor, width: 3)),
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: style.mutedColor),
          child: _children(block.children),
        ),
      ),
      ListBlock() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final (int index, ListItem item) in block.items.indexed)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: block.ordered ? 36 : 28,
                  child: _ListMarker(
                    item: item,
                    label: block.ordered ? '${block.start + index}.' : '•',
                    style: style,
                  ),
                ),
                Expanded(child: _children(item.children)),
              ],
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
                      padding: const EdgeInsets.fromLTRB(0, 6, 20, 6),
                      child: _text(
                        cell,
                        index == 0
                            ? style.body.copyWith(fontWeight: FontWeight.w700)
                            : style.body,
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
      RuleBlock() => Divider(color: style.ruleColor, height: 16),
      LiteralBlock() => Text(block.text, style: style.body),
    };
    return Padding(
      padding: EdgeInsets.only(bottom: style.blockSpacing),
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
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Align(
        alignment: Alignment.topLeft,
        child: Icon(
          checked ? Icons.check_box : Icons.check_box_outline_blank,
          size: 20,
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
    required this.onOpenLink,
  });

  final List<MarkdownInline> inlines;
  final TextStyle textStyle;
  final MarkdownStyle style;
  final ValueChanged<String>? onOpenLink;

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
    if (link != null && widget.onOpenLink != null) {
      final TapGestureRecognizer tap = TapGestureRecognizer()
        ..onTap = () => widget.onOpenLink!(link);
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
            text: node.alt.isEmpty ? '[image]' : '[image: ${node.alt}]',
            recognizer: recognizer,
            style: TextStyle(
              fontStyle: FontStyle.italic,
              color: link == null ? style.mutedColor : null,
            ),
          ),
          LineBreakInline() => const TextSpan(text: '\n'),
        },
    ];
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    return Text.rich(
      TextSpan(children: _spans(widget.inlines, null)),
      style: widget.textStyle,
    );
  }
}
