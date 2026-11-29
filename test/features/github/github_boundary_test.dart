import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Boundaries of the GitHub adapter (M7; ADR-017, section 8).
void main() {
  List<File> dartFiles(String dir) => <File>[
    for (final FileSystemEntity f in Directory(dir).listSync(recursive: true))
      if (f is File && f.path.endsWith('.dart')) f,
  ];

  test('only the Android adapter imports flutter_secure_storage', () {
    final RegExp import = RegExp(
      r'''^\s*import\s+['"]package:flutter_secure_storage''',
      multiLine: true,
    );
    expect(
      <String>[
        for (final File f in dartFiles('lib'))
          if (import.hasMatch(f.readAsStringSync())) p.normalize(f.path),
      ],
      <String>[
        p.join(
          'lib',
          'features',
          'github',
          'data',
          'android_secure_store.dart',
        ),
      ],
    );
  });

  test('sync names no provider: nothing in it imports GitHub (F5)', () {
    final RegExp github = RegExp(
      r'''import\s+['"][^'"]*github[^'"]*['"]''',
      caseSensitive: false,
    );
    expect(<String>[
      for (final File f in dartFiles(p.join('lib', 'features', 'sync')))
        if (github.hasMatch(f.readAsStringSync())) f.path,
    ], isEmpty);
  });

  test('no client secret or private key is anywhere in the app', () {
    final RegExp secret = RegExp(
      r'client_secret\s*[:=]|BEGIN (RSA )?PRIVATE KEY|PLUMO_GITHUB_CLIENT_SECRET',
    );
    expect(<String>[
      for (final File f in dartFiles('lib'))
        if (secret.hasMatch(f.readAsStringSync())) f.path,
    ], isEmpty);
  });

  test('no widget or presentation file calls HTTP, Git, or secure storage', () {
    final RegExp forbidden = RegExp(
      r'''import\s+['"](dart:io|package:git2dart|package:flutter_secure_storage|[^'"]*/data/[^'"]*)['"]''',
    );
    final List<String> offenders = <String>[
      for (final File f in dartFiles(p.join('lib', 'features', 'github')))
        if (f.path.contains('${p.separator}presentation${p.separator}') &&
            forbidden.hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(offenders, isEmpty);
  });
}
