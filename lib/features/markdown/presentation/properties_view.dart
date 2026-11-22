import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../domain/front_matter.dart';
import '../domain/tag_name.dart';
import 'markdown_view.dart';

/// A note's front matter in Reading (ADR-019, section 9): muted and
/// read-only. Tags show as tappable chips, the content shows exactly as
/// written (never re-rendered from parsed YAML), and every problem is
/// named.
class PropertiesView extends StatelessWidget {
  const PropertiesView({
    super.key,
    required this.frontMatter,
    required this.style,
    this.onOpenTag,
    this.found,
  });

  final FrontMatter frontMatter;
  final MarkdownStyle style;
  final TagTap? onOpenTag;

  /// Matches of Find in note to highlight in the content, which is found
  /// by [frontMatter] as its container (see `readingTexts`).
  final FoundRanges? found;

  /// The content as shown: as written, without trailing blank space, so a
  /// prefix of the source from `block.contentStart`.
  static String shownContent(FrontMatter frontMatter) =>
      frontMatter.content.trimRight();

  /// Whether there is anything to show. An empty block has nothing.
  static bool hasContent(FrontMatter frontMatter) =>
      frontMatter.content.trim().isNotEmpty || frontMatter.problems.isNotEmpty;

  /// How [problem] is put to the user.
  static String describe(FrontMatterProblem problem) => switch (problem) {
    MalformedFrontMatter(:final String reason) =>
      'These properties could not be read: $reason',
    UnsupportedTagValue(:final String source) => 'Not a tag: $source',
  };

  @override
  Widget build(BuildContext context) {
    final String content = shownContent(frontMatter);
    final List<FoundRange> ranges =
        found?.call(frontMatter) ?? const <FoundRange>[];
    final TextStyle contentStyle = style.code.copyWith(color: style.mutedColor);
    return Semantics(
      container: true,
      label: 'Properties',
      child: Container(
        margin: EdgeInsets.only(bottom: style.paragraphSpacing),
        padding: const EdgeInsets.all(Space.m),
        decoration: BoxDecoration(
          color: style.codeBackground,
          borderRadius: BorderRadius.circular(Space.xs),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (frontMatter.tags.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: Space.s),
                child: Wrap(
                  spacing: Space.s,
                  runSpacing: Space.xs,
                  children: <Widget>[
                    for (final Tag tag in frontMatter.tags)
                      _TagChip(tag: tag, style: style, onOpenTag: onOpenTag),
                  ],
                ),
              ),
            if (content.isNotEmpty)
              ranges.isEmpty
                  ? Text(content, style: contentStyle)
                  : Text.rich(
                      TextSpan(
                        children: highlightFound(
                          <InlineSpan>[TextSpan(text: content)],
                          ranges,
                          PlumoColors.of(context),
                        ),
                      ),
                      style: contentStyle,
                    ),
            for (final FrontMatterProblem problem in frontMatter.problems)
              Padding(
                padding: const EdgeInsets.only(top: Space.s),
                child: Text(
                  describe(problem),
                  style: style.body.copyWith(
                    color: style.mutedColor,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({required this.tag, required this.style, this.onOpenTag});

  final Tag tag;
  final MarkdownStyle style;
  final TagTap? onOpenTag;

  @override
  Widget build(BuildContext context) {
    final Widget label = Text(
      '#${tag.name}',
      style: style.body.copyWith(color: style.linkColor),
    );
    final TagTap? open = onOpenTag;
    if (open == null) {
      return label;
    }
    return Semantics(
      button: true,
      label: 'tag ${tag.name}',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(onTap: () => open(tag), child: label),
      ),
    );
  }
}
