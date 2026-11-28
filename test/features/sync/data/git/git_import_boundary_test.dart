import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Only the Git adapter imports git2dart (ADR-014, section 1), so no
/// git2dart type can reach a port, the domain, or the UI.
void main() {
  test('only the Git adapter imports git2dart', () {
    final String adapter = p.join('lib', 'features', 'sync', 'data', 'git');
    final RegExp gitImport = RegExp(
      r'''^\s*(import|export)\s+['"]package:git2dart(_binaries)?/''',
      multiLine: true,
    );
    final List<String> outside = <String>[
      for (final FileSystemEntity f in Directory(
        'lib',
      ).listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            !p.isWithin(adapter, f.path) &&
            gitImport.hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(outside, isEmpty);
  });
}
