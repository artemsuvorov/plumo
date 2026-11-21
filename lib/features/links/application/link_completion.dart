import '../../markdown/data/markdown_package_parser.dart';
import '../../markdown/domain/wiki_link_locator.dart';

/// Where a wiki-link suggestion applies: the caret is in the target of an
/// unfinished or open `[[...` link (M4 slice 9).
final class LinkCompletion {
  const LinkCompletion({
    required this.start,
    required this.end,
    required this.query,
    required this.closed,
  });

  /// The range of the note's text that a chosen target replaces: from the
  /// start of the target as typed to the caret, or to the end of the
  /// target when the link is already closed after the caret.
  final int start;
  final int end;

  /// What was typed so far, to match titles against.
  final String query;

  /// Whether `]]` already closes the link on this line; otherwise inserting
  /// adds it.
  final bool closed;

  @override
  String toString() =>
      'LinkCompletion($start-$end "$query"${closed ? ' closed' : ''})';
}

/// Above this many characters, notes get no suggestions: deciding where
/// one applies reads the whole note on every caret move.
const int linkCompletionLimit = 20000;

/// Whether [caret] in [text] is in a wiki link's target, as the link
/// locator and the parser read the note (ADR-011, sections 2 and 3): not
/// in code, an escape, an embed, or a Markdown link. Null when not, or
/// when the two readings disagree.
LinkCompletion? linkCompletionAt(String text, int caret) {
  if (caret < 2 || caret > text.length || text.length > linkCompletionLimit) {
    return null;
  }
  final int lineStart = text.lastIndexOf('\n', caret - 1) + 1;
  final int open = text.lastIndexOf('[[', caret - 2);
  if (open < lineStart) {
    return null;
  }
  final String typed = text.substring(open + 2, caret);
  if (_endsTarget.hasMatch(typed)) {
    // After a label or heading separator, or a bracket: not the target.
    return null;
  }
  // What follows on the line: a closing `]]` before any new `[[` closes
  // this link; the target then runs to the first separator.
  int lineEnd = text.indexOf('\n', caret);
  if (lineEnd < 0) {
    lineEnd = text.length;
  }
  final String rest = text.substring(caret, lineEnd);
  final int close = rest.indexOf(']]');
  final int nextOpen = rest.indexOf('[[');
  final bool closed = close >= 0 && (nextOpen < 0 || close < nextOpen);
  int end = caret;
  if (closed) {
    final Match? stop = _endsTarget.firstMatch(rest);
    end = caret + (stop?.start ?? close);
  }
  // Read the note as if the link were closed here, with the same locator
  // and parser check that every other link feature uses.
  // Right after `[[` the target is still empty, which is not a link; a
  // placeholder character stands in for what will be typed.
  final String placeholder = typed.trim().isEmpty && end == caret ? 'x' : '';
  final String probe =
      '${text.substring(0, caret)}$placeholder'
      '${closed ? '' : ']]'}${text.substring(caret)}';
  final ({List<LocatedWikiLink> links, bool agrees}) located =
      locateWikiLinksChecked(probe, parseMarkdown(probe));
  if (!located.agrees) {
    return null;
  }
  final bool inLink = located.links.any(
    (LocatedWikiLink link) =>
        link.start == open && caret + placeholder.length <= link.end - 2,
  );
  if (!inLink) {
    return null;
  }
  final int leading = typed.length - typed.trimLeft().length;
  return LinkCompletion(
    start: open + 2 + leading,
    end: end,
    query: typed.trimLeft(),
    closed: closed,
  );
}

/// Characters that end a target: the label or heading separator, a bracket.
final RegExp _endsTarget = RegExp(r'[|#\[\]]');

/// [text] with [target] put in for [completion], and where the caret goes:
/// after the closing `]]`, which is added when the link was not closed,
/// or right after the target when a heading or label follows.
({String text, int caret}) applyLinkCompletion(
  String text,
  LinkCompletion completion,
  String target,
) {
  final String after = text.substring(completion.end);
  final String insert = completion.closed ? target : '$target]]';
  final String result = text.substring(0, completion.start) + insert + after;
  final int targetEnd = completion.start + target.length;
  final int caret = completion.closed
      ? (after.startsWith(']]') ? targetEnd + 2 : targetEnd)
      : targetEnd + 2;
  return (text: result, caret: caret);
}
