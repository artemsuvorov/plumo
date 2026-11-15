import 'dart:isolate';

import '../data/markdown_package_parser.dart';
import '../domain/markdown_document.dart';

/// Parses note text into a [MarkdownDocument] without stalling the UI.
///
/// Short notes are parsed directly, which takes a few milliseconds. Notes of
/// [backgroundThreshold] characters or more are parsed in a background
/// isolate: a 10,000-line note takes about 300 ms to parse (see the M3.0
/// spike), far longer than a frame.
final class MarkdownParser {
  const MarkdownParser({
    this.backgroundThreshold = 20000,
    this.parse = parseMarkdown,
    this.runInBackground = _runInIsolate,
  });

  /// Length in UTF-16 code units from which parsing moves off the caller's
  /// isolate. 20,000 is roughly a thousand lines.
  final int backgroundThreshold;

  /// The synchronous parser. It must be a top-level or static function so
  /// that it can be sent to another isolate.
  final MarkdownDocument Function(String source) parse;

  /// Runs [parse] on [source] somewhere other than the caller's isolate.
  final Future<MarkdownDocument> Function(
    MarkdownDocument Function(String source) parse,
    String source,
  )
  runInBackground;

  Future<MarkdownDocument> parseNote(String source) {
    if (source.length < backgroundThreshold) {
      return Future<MarkdownDocument>.value(parse(source));
    }
    return runInBackground(parse, source);
  }
}

Future<MarkdownDocument> _runInIsolate(
  MarkdownDocument Function(String source) parse,
  String source,
) => Isolate.run(() => parse(source));
