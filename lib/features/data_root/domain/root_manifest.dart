/// The list of what a data root holds, for copying it and proving the copy
/// (ADR-016, section 7, step 1): every folder, and every file with its
/// size and SHA-256, by its path relative to the root.
library;

import 'data_root_records.dart';

/// The root's own records, which a move never copies or compares: the
/// lock file is the lock, the lease belongs to the move, and the
/// destination gets its own marker with its own ID.
const Set<String> rootRecordNames = <String>{
  DataRootFileNames.rootLock,
  DataRootFileNames.lease,
  DataRootFileNames.marker,
};

/// One file: its size and its SHA-256 as lowercase hex.
final class ManifestFile {
  const ManifestFile({required this.size, required this.sha256});

  final int size;
  final String sha256;

  @override
  bool operator ==(Object other) =>
      other is ManifestFile && other.size == size && other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(size, sha256);

  @override
  String toString() => '$size bytes, $sha256';
}

/// What a root holds. Paths are relative, with `/` separators, and
/// compared exactly: a copy keeps every name as it is.
final class RootManifest {
  RootManifest({
    required Map<String, ManifestFile> files,
    required Set<String> folders,
  }) : files = Map<String, ManifestFile>.unmodifiable(files),
       folders = Set<String>.unmodifiable(folders);

  final Map<String, ManifestFile> files;
  final Set<String> folders;

  /// The bytes of every file together.
  int get totalBytes =>
      files.values.fold<int>(0, (int sum, ManifestFile f) => sum + f.size);

  /// The longest relative path, in characters, for path-length checks.
  int get longestPath => <String>[...files.keys, ...folders].fold<int>(
    0,
    (int longest, String path) => path.length > longest ? path.length : longest,
  );

  /// Every way [other] differs from this manifest, as readable lines for
  /// diagnostics; empty when they hold the same.
  List<String> differencesFrom(RootManifest other) {
    final List<String> out = <String>[];
    for (final String folder in folders.difference(other.folders)) {
      out.add('folder $folder is missing');
    }
    for (final String folder in other.folders.difference(folders)) {
      out.add('folder $folder was added');
    }
    for (final MapEntry<String, ManifestFile> e in files.entries) {
      final ManifestFile? found = other.files[e.key];
      if (found == null) {
        out.add('file ${e.key} is missing');
      } else if (found != e.value) {
        out.add('file ${e.key} differs: ${e.value} became $found');
      }
    }
    for (final String path in other.files.keys) {
      if (!files.containsKey(path)) {
        out.add('file $path was added');
      }
    }
    return out..sort();
  }
}
