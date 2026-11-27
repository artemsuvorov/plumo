/// Reads a data root's manifest from disk (ADR-016, section 7, step 1),
/// reading only.
///
/// Links are never followed. A symbolic link or a junction anywhere in the
/// root refuses the whole root instead of being skipped or copied: Plumo
/// never creates one, so it was put there by something else, and following
/// it could copy, or later delete, data outside the root.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../domain/root_manifest.dart';
import 'file_failures.dart';

/// Why a root's manifest could not be read.
sealed class ManifestException implements Exception {
  const ManifestException(this.path);

  /// Relative to the root, with `/` separators; empty for the root itself.
  final String path;
}

/// A link, junction, or other entry that is neither a file nor a folder.
final class ManifestHasLink extends ManifestException {
  const ManifestHasLink(super.path);

  @override
  String toString() => 'ManifestHasLink($path)';
}

/// An entry could not be listed or read.
final class ManifestUnreadable extends ManifestException {
  const ManifestUnreadable(super.path, this.kind, this.reason);

  final FileFailureKind kind;

  /// For diagnostics, not for the user.
  final String reason;

  @override
  String toString() => 'ManifestUnreadable($path, $kind: $reason)';
}

/// The manifest of [root], without its own records ([rootRecordNames] at
/// its top level). Throws [ManifestException].
Future<RootManifest> readRootManifest(String root) async {
  final Map<String, ManifestFile> files = <String, ManifestFile>{};
  final Set<String> folders = <String>{};
  final FileSystemEntityType rootType = await FileSystemEntity.type(
    root,
    followLinks: false,
  );
  if (rootType == FileSystemEntityType.link) {
    throw const ManifestHasLink('');
  }
  if (rootType != FileSystemEntityType.directory) {
    throw ManifestUnreadable(
      '',
      FileFailureKind.missing,
      'the root is not a folder',
    );
  }
  Future<void> walk(Directory folder, String relative) async {
    final List<FileSystemEntity> entries;
    try {
      entries = await folder.list(followLinks: false).toList();
    } on FileSystemException catch (error) {
      throw ManifestUnreadable(
        relative,
        classifyFileFailure(error),
        describeFileFailure(error),
      );
    }
    entries.sort((a, b) => a.path.compareTo(b.path));
    for (final FileSystemEntity entry in entries) {
      final String name = p.basename(entry.path);
      final String path = relative.isEmpty ? name : '$relative/$name';
      if (relative.isEmpty && rootRecordNames.contains(name)) {
        continue;
      }
      switch (entry) {
        case Link():
          throw ManifestHasLink(path);
        case Directory():
          folders.add(path);
          await walk(entry, path);
        case File():
          files[path] = await hashFile(entry, path);
        default:
          throw ManifestHasLink(path);
      }
    }
  }

  await walk(Directory(root), '');
  return RootManifest(files: files, folders: folders);
}

/// How much a hash or copy reads at a time.
const int readChunkBytes = 1 << 20;

/// The size and SHA-256 of [file], read once from start to end. [path]
/// names it in a [ManifestUnreadable].
///
/// Reads through a [RandomAccessFile]: on Windows, `File.openRead` on a
/// range another handle has locked neither fails nor ends, while a read
/// here fails with the lock violation.
Future<ManifestFile> hashFile(File file, String path) async {
  final _DigestSink digest = _DigestSink();
  final ByteConversionSink sink = sha256.startChunkedConversion(digest);
  int size = 0;
  try {
    final RandomAccessFile handle = await file.open();
    try {
      while (true) {
        final List<int> chunk = await handle.read(readChunkBytes);
        if (chunk.isEmpty) {
          break;
        }
        size += chunk.length;
        sink.add(chunk);
      }
    } finally {
      await handle.close();
    }
  } on FileSystemException catch (error) {
    throw ManifestUnreadable(
      path,
      classifyFileFailure(error),
      describeFileFailure(error),
    );
  }
  sink.close();
  return ManifestFile(size: size, sha256: digest.value.toString());
}

final class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
