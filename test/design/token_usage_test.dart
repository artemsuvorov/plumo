import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Values that only the design layer (`lib/design/`) may write down.
final Map<String, RegExp> _forbidden = <String, RegExp>{
  'color literal': RegExp(r'\bColor\(0x|\bColors\.(?!transparent\b)'),
  'font size': RegExp(r'fontSize:\s*\d'),
  'radius': RegExp(r'Radius\.circular\(\s*\d'),
  'spacing': RegExp(
    r'EdgeInsets\.\w+\([^)]*(?<![\w.])(?:[1-9]\d*(?:\.\d+)?|0\.\d+)\b',
  ),
  'gap': RegExp(r'SizedBox\(\s*(?:width|height):\s*\d'),
  'icon size': RegExp(r'\bsize:\s*\d'),
  'icon outside PlumoIcons': RegExp(r'(?<!Plumo)\bIcons\.'),
};

/// Files not yet moved to tokens, with the slice that moves them.
const Set<String> _pending = <String>{
  // M3.5 slice 2, document typography.
  'lib/features/markdown/presentation/markdown_view.dart',
  'lib/features/markdown/presentation/markdown_editing_controller.dart',
};

void main() {
  test('widgets outside the design layer use tokens only', () {
    final List<String> offences = <String>[];
    final Iterable<File> sources = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'));
    for (final File file in sources) {
      final String path = file.path.replaceAll(r'\', '/');
      if (path.startsWith('lib/design/') || _pending.contains(path)) {
        continue;
      }
      final List<String> lines = file.readAsLinesSync();
      for (final (int index, String line) in lines.indexed) {
        if (line.trimLeft().startsWith('//')) {
          continue;
        }
        for (final MapEntry<String, RegExp> rule in _forbidden.entries) {
          if (rule.value.hasMatch(line)) {
            offences.add('$path:${index + 1} ${rule.key}: ${line.trim()}');
          }
        }
      }
    }
    expect(offences, isEmpty, reason: offences.join('\n'));
  });
}
