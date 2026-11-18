import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:plumo/features/notes/domain/note_text_format.dart';

/// The `links_vault` fixture: notes whose links exercise ADR-011, and the
/// outcomes it expects (`test/fixtures/links_vault.json`).
///
/// Tests that change files copy the vault with [copyLinksVault] first; the
/// fixture itself is never modified.
const String linksVaultPath = 'test/fixtures/links_vault';

/// The expected outcomes, keyed by vault-relative note path.
Map<String, Object?> linksVaultManifest() =>
    jsonDecode(File('test/fixtures/links_vault.json').readAsStringSync())
        as Map<String, Object?>;

/// Reads the note at vault-relative [path] as the editor would see it.
String linksVaultNote(String path) => decodeNote(
  File(p.joinAll(<String>[linksVaultPath, ...path.split('/')]))
      .readAsBytesSync(),
).text;

/// Copies the fixture into [destination], hidden entries included.
void copyLinksVault(Directory destination) {
  final Directory source = Directory(linksVaultPath);
  for (final FileSystemEntity entity in source.listSync(recursive: true)) {
    final String relative = p.relative(entity.path, from: source.path);
    final String target = p.join(destination.path, relative);
    if (entity is Directory) {
      Directory(target).createSync(recursive: true);
    } else if (entity is File) {
      Directory(p.dirname(target)).createSync(recursive: true);
      entity.copySync(target);
    }
  }
}
