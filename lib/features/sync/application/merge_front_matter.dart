/// The front-matter rule for automatic merges (doc 16, "Front matter";
/// ADR-019): a merged note whose block the merge broke is not accepted.
/// The block is read, never re-serialized.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../markdown/data/yaml_front_matter_reader.dart';
import '../../markdown/domain/front_matter.dart';

/// Whether the merged note's front matter may be accepted: false only when
/// its block is malformed, or unclosed where an input had a block, and the
/// block is not exactly as one side wrote it. A note that is not UTF-8
/// text has no front matter to break.
bool mergedFrontMatterAccepted(
  Uint8List merged,
  Uint8List local,
  Uint8List remote,
) {
  final String? m = _textOf(merged);
  if (m == null) {
    return true;
  }
  final FrontMatterSplit split = splitFrontMatter(m);
  final String? l = _textOf(local);
  final String? r = _textOf(remote);
  bool hadBlock(String? t) => t != null && splitFrontMatter(t).block != null;
  final bool broken =
      (split.block != null && readFrontMatter(m, split.block!).malformed) ||
      (split.unclosed && (hadBlock(l) || hadBlock(r)));
  if (!broken) {
    return true;
  }
  final String? mine = _blockOf(m);
  return mine != null && (mine == _blockOf(l) || mine == _blockOf(r));
}

String? _textOf(Uint8List bytes) {
  try {
    final String text = utf8.decode(bytes);
    return text.startsWith('﻿') ? text.substring(1) : text;
  } on FormatException {
    return null;
  }
}

/// The block's text as written, or the whole text when it opens a block it
/// never closes; null when there is none.
String? _blockOf(String? text) {
  if (text == null) {
    return null;
  }
  final FrontMatterSplit s = splitFrontMatter(text);
  if (s.block != null) {
    return text.substring(0, s.block!.end);
  }
  return s.unclosed ? text : null;
}
