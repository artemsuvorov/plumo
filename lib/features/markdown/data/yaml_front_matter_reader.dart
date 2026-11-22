/// Reads a front-matter block with `package:yaml` (ADR-019, sections 3
/// and 4). Read-only: nothing here serializes YAML or changes the text.
library;

import 'package:yaml/yaml.dart';

import '../domain/front_matter.dart';
import '../domain/tag_name.dart';

/// Reads the block of [text] that [block] locates. Never throws for any
/// content: what cannot be read becomes a [FrontMatterProblem].
FrontMatter readFrontMatter(String text, FrontMatterBlock block) {
  final YamlNode root;
  try {
    root = loadYamlNode(block.contentOf(text));
  } on FormatException catch (error) {
    // YamlException is one; duplicate keys are rejected this way too.
    return _malformed(text, block, error.message);
  }
  if (root is YamlScalar && root.value == null) {
    // Empty content, blank lines, or only comments: valid, no fields.
    return FrontMatter(
      block: block,
      content: block.contentOf(text),
      tags: const <Tag>[],
      problems: const <FrontMatterProblem>[],
    );
  }
  if (root is! YamlMap) {
    return _malformed(text, block, 'The properties are not a list of keys.');
  }
  final List<Tag> tags = <Tag>[];
  final List<FrontMatterProblem> problems = <FrontMatterProblem>[];
  final Set<String> keys = <String>{};
  void tagFrom(YamlNode node) {
    final Object? value = node is YamlScalar ? node.value : null;
    if (value is String && isTagName(value)) {
      final Tag tag = Tag(value);
      if (keys.add(tag.key)) {
        tags.add(tag);
      }
    } else {
      // A block node's span ends with its line end; the report needs
      // only what was written up to there.
      problems.add(UnsupportedTagValue(node.span.text.trimRight()));
    }
  }

  for (final MapEntry<dynamic, YamlNode> entry in root.nodes.entries) {
    final Object? key = entry.key is YamlScalar
        ? (entry.key as YamlScalar).value
        : entry.key;
    if (key != 'tags') {
      continue;
    }
    switch (entry.value) {
      case YamlScalar(value: null):
        break;
      case final YamlList list:
        list.nodes.forEach(tagFrom);
      case final YamlNode node:
        tagFrom(node);
    }
  }
  return FrontMatter(
    block: block,
    content: block.contentOf(text),
    tags: tags,
    problems: problems,
  );
}

FrontMatter _malformed(String text, FrontMatterBlock block, String reason) =>
    FrontMatter(
      block: block,
      content: block.contentOf(text),
      tags: const <Tag>[],
      problems: <FrontMatterProblem>[MalformedFrontMatter(reason)],
    );
