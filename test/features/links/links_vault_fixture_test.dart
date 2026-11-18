import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/links_vault.dart';

/// Keeps the `links_vault` manifest honest until the link features that
/// consume it exist: every path it names exists (or, for a target to
/// create, does not), and every link it lists is written in its note.
void main() {
  final Map<String, Object?> notes =
      linksVaultManifest()['notes']! as Map<String, Object?>;

  bool exists(String path) =>
      File(p.joinAll(<String>[linksVaultPath, ...path.split('/')]))
          .existsSync();

  test('the manifest covers every visible note of the vault', () {
    final List<String> visible =
        <String>[
          for (final FileSystemEntity entity in Directory(
            linksVaultPath,
          ).listSync(recursive: true))
            if (entity is File)
              p.split(p.relative(entity.path, from: linksVaultPath)).join('/'),
        ]..removeWhere(
          (String path) => path.split('/').any((s) => s.startsWith('.')),
        );
    expect(notes.keys.toSet(), visible.toSet());
    expect(exists('.hidden/Secret.md'), isTrue);
  });

  for (final MapEntry<String, Object?> note in notes.entries) {
    test('${note.key} contains what the manifest expects', () {
      final String text = linksVaultNote(note.key);
      final Map<String, Object?> expected = note.value! as Map<String, Object?>;
      int from = 0;
      for (final Object? item in expected['links']! as List<Object?>) {
        final Map<String, Object?> link = item! as Map<String, Object?>;
        final String raw = link['raw']! as String;
        final int at = text.indexOf(raw, from);
        expect(at, isNonNegative, reason: '$raw, in source order');
        from = at + raw.length;
        switch (link['outcome']) {
          case 'resolved':
            expect(exists(link['note']! as String), isTrue, reason: raw);
          case 'ambiguous':
            for (final Object? candidate in link['candidates']! as List) {
              expect(exists(candidate! as String), isTrue, reason: raw);
            }
          case 'unresolved':
            final String? create = link['create'] as String?;
            if (create != null) {
              expect(exists(create), isFalse, reason: raw);
            }
          case 'invalid':
            break;
          default:
            fail('Unknown outcome for $raw');
        }
      }
      for (final Object? literal in expected['notLinks']! as List<Object?>) {
        expect(text, contains(literal! as String));
      }
      for (final Object? heading in expected['headings']! as List<Object?>) {
        expect(text, contains(heading! as String));
      }
    });
  }
}
