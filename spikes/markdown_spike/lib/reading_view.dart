/// Spike: Reading mode drawn by our own widgets from the app-owned model.
library;

import 'package:material_ui/material_ui.dart';

import 'model.dart';

class ReadingView extends StatelessWidget {
  const ReadingView({required this.document, this.onLink, super.key});

  final MdDocument document;
  final void Function(String destination, {required bool wiki})? onLink;

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(24),
        itemCount: document.blocks.length,
        itemBuilder: (BuildContext context, int i) =>
            _Block(document.blocks[i], onLink),
      ),
    );
  }
}

class _Block extends StatelessWidget {
  const _Block(this.block, this.onLink);

  final MdBlock block;
  final void Function(String destination, {required bool wiki})? onLink;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextStyle body = theme.textTheme.bodyLarge!;
    final MdBlock b = block;
    final Widget child = switch (b) {
      MdHeading() => Text.rich(
        _span(context, b.inlines),
        style: switch (b.level) {
          1 => theme.textTheme.headlineMedium,
          2 => theme.textTheme.headlineSmall,
          _ => theme.textTheme.titleLarge,
        },
      ),
      MdParagraph() => Text.rich(_span(context, b.inlines), style: body),
      MdCodeBlock() => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          b.text.trimRight(),
          style: body.copyWith(fontFamily: 'monospace', fontSize: 14),
        ),
      ),
      MdQuote() => Container(
        padding: const EdgeInsets.only(left: 12),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: theme.dividerColor, width: 2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (final MdBlock c in b.children) _Block(c, onLink),
          ],
        ),
      ),
      MdList() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final (int i, MdListItem item) in b.items.indexed)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 28,
                  child: item.checked != null
                      ? Icon(
                          item.checked!
                              ? Icons.check_box
                              : Icons.check_box_outline_blank,
                          size: 18,
                          semanticLabel: item.checked! ? 'done' : 'to do',
                        )
                      : Text(b.ordered ? '${i + 1}.' : '•', style: body),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      for (final MdBlock c in item.children) _Block(c, onLink),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
      MdTable() => Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        border: TableBorder(
          horizontalInside: BorderSide(color: theme.dividerColor),
        ),
        children: <TableRow>[
          for (final List<List<MdInline>> row in <List<List<MdInline>>>[
            b.header,
            ...b.rows,
          ])
            TableRow(
              children: <Widget>[
                for (final List<MdInline> cell in row)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(0, 6, 16, 6),
                    child: Text.rich(_span(context, cell), style: body),
                  ),
              ],
            ),
        ],
      ),
      MdRule() => const Divider(),
      MdLiteral() => Text(b.text, style: body),
    };
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: child);
  }

  InlineSpan _span(BuildContext context, List<MdInline> inlines) {
    final Color accent = Theme.of(context).colorScheme.primary;
    return TextSpan(
      children: <InlineSpan>[
        for (final MdInline node in inlines)
          switch (node) {
            MdText() => TextSpan(text: node.text),
            MdStyled() => TextSpan(
              style: switch (node.style) {
                MdStyle.emphasis => const TextStyle(
                  fontStyle: FontStyle.italic,
                ),
                MdStyle.strong => const TextStyle(fontWeight: FontWeight.bold),
                MdStyle.strike => const TextStyle(
                  decoration: TextDecoration.lineThrough,
                ),
              },
              children: <InlineSpan>[_span(context, node.children)],
            ),
            MdCode() => TextSpan(
              text: node.text,
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            MdLink() => WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: InkWell(
                onTap: () => onLink?.call(node.destination, wiki: false),
                child: Text.rich(
                  _span(context, node.children),
                  style: TextStyle(color: accent),
                ),
              ),
            ),
            MdWikiLink() => WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: InkWell(
                onTap: () => onLink?.call(node.target, wiki: true),
                child: Text(
                  node.label,
                  style: TextStyle(
                    color: accent,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ),
            MdImage() => TextSpan(
              text: '[image: ${node.alt}]',
              style: const TextStyle(fontStyle: FontStyle.italic),
            ),
            MdLineBreak() => const TextSpan(text: '\n'),
          },
      ],
    );
  }
}
