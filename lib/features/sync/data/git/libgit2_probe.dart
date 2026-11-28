/// Proof that the bundled libgit2 loads and works on this platform
/// (ADR-014, section 2; M6 slice 1). The Git adapter is the only code that
/// imports git2dart; this probe is its first file.
library;

import 'dart:io';

import 'package:git2dart/git2dart.dart' as g2;

/// The libgit2 release Plumo is pinned to (ADR-014). A different loaded
/// version means the pins and the regression gate no longer hold.
const String pinnedLibgit2Version = '1.9.7';

/// What [probeLibgit2] found.
final class Libgit2Probe {
  const Libgit2Probe({required this.version, required this.bareRepository});

  /// The version the loaded library reports.
  final String version;

  /// Whether a bare repository created and reopened in a scratch folder
  /// reported itself as bare, which shows the library does real work, not
  /// only that it loaded.
  final bool bareRepository;

  @override
  String toString() => 'libgit2 $version, bare repository: $bareRepository';
}

/// Loads libgit2, then creates a bare repository in a new folder inside
/// [scratch] and opens it again by its Git directory. The folder is removed
/// afterwards. Throws if the library cannot be loaded or used.
Libgit2Probe probeLibgit2(Directory scratch) {
  final String version = g2.Libgit2.version;
  final Directory dir = scratch.createTempSync('libgit2_probe_');
  try {
    g2.Repository.initBasic(path: dir.path, bare: true).free();
    final g2.Repository reopened = g2.Repository.openBare(dir.path);
    try {
      return Libgit2Probe(version: version, bareRepository: reopened.isBare);
    } finally {
      reopened.free();
    }
  } finally {
    dir.deleteSync(recursive: true);
  }
}
