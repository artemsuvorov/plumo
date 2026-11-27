/// Copies a data root's content, entry by entry, into a destination that
/// holds none of it (ADR-016, section 7, step 1).
///
/// - Every folder and file is created new: an entry already in its place
///   stops the copy, so nothing is ever overwritten.
/// - Only the entries of the source's manifest are copied, by their
///   relative paths; the manifest reader has already refused links, and
///   nothing here follows one.
/// - Each file is hashed again while it is read; a file that no longer
///   matches its manifest entry stops the copy as a changed source.
/// - Each file is flushed before the next one starts.
/// - What was created is recorded, so a failed copy removes exactly that
///   and nothing else.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../domain/root_manifest.dart';
import 'file_failures.dart';
import 'root_manifest_reader.dart';

/// Called before each step of a copy, for tests that inject a failure, a
/// change, or a crash there. Steps: `folder:<path>`, `file:<path>`, and
/// `chunk:<path>` after each chunk written.
typedef CopyHook = Future<void> Function(String step);

/// Why a copy stopped.
sealed class CopyException implements Exception {
  const CopyException(this.path);

  /// Relative to the root, with `/` separators.
  final String path;
}

/// Something is already where an entry would be created.
final class CopyConflict extends CopyException {
  const CopyConflict(super.path);

  @override
  String toString() => 'CopyConflict($path)';
}

/// A source file no longer matches its manifest entry.
final class CopySourceChanged extends CopyException {
  const CopySourceChanged(super.path);

  @override
  String toString() => 'CopySourceChanged($path)';
}

/// Reading, writing, or flushing an entry failed.
final class CopyEntryFailed extends CopyException {
  const CopyEntryFailed(super.path, this.kind, this.reason);

  final FileFailureKind kind;

  /// For diagnostics, not for the user.
  final String reason;

  @override
  String toString() => 'CopyEntryFailed($path, $kind: $reason)';
}

/// Copies the entries of [manifest] from [source] into [destination].
final class RootCopier {
  RootCopier({
    required this.source,
    required this.destination,
    required this.manifest,
    this.hook,
    String Function(String path)? map,
  }) : map = map ?? _same;

  final String source;
  final String destination;
  final RootManifest manifest;
  final CopyHook? hook;

  /// Where each of the source's relative paths goes in the destination;
  /// the same path unless the layouts differ.
  final String Function(String path) map;

  static String _same(String path) => path;

  /// What this copier created, oldest first, as relative paths in the
  /// destination.
  List<String> get created => List<String>.unmodifiable(_created);
  final List<String> _created = <String>[];

  /// Copies every folder, parents first, then every file. Throws
  /// [CopyException]; what was created until then stays, for [removeCreated].
  Future<void> copy() async {
    final List<String> folders = manifest.mapped(map).folders.toList()..sort();
    for (final String folder in folders) {
      await _guard(folder, () async {
        await hook?.call('folder:$folder');
        final Directory target = Directory(_in(destination, folder));
        await _mustBeFree(folder, target.path);
        // Not recursive: its parent was created before it.
        await target.create();
        _created.add(folder);
      });
    }
    final List<String> files = manifest.files.keys.toList()..sort();
    for (final String file in files) {
      await _copyFile(file, manifest.files[file]!);
    }
  }

  Future<void> _copyFile(String path, ManifestFile expected) async {
    final String to = map(path);
    await _guard(to, () async {
      await hook?.call('file:$path');
      final File target = File(_in(destination, to));
      await _mustBeFree(to, target.path);
      final RandomAccessFile input = await File(_in(source, path)).open();
      try {
        await target.create(exclusive: true);
        _created.add(to);
        final RandomAccessFile output = await target.open(
          mode: FileMode.writeOnlyAppend,
        );
        final _DigestSink digest = _DigestSink();
        final ByteConversionSink sink = sha256.startChunkedConversion(digest);
        int size = 0;
        try {
          while (true) {
            final List<int> chunk = await input.read(readChunkBytes);
            if (chunk.isEmpty) {
              break;
            }
            size += chunk.length;
            sink.add(chunk);
            await output.writeFrom(chunk);
            await hook?.call('chunk:$path');
          }
          await output.flush();
        } finally {
          await output.close();
        }
        sink.close();
        if (ManifestFile(size: size, sha256: digest.value.toString()) !=
            expected) {
          throw CopySourceChanged(path);
        }
      } finally {
        await input.close();
      }
    });
  }

  /// Removes what this copier created, newest first, without following
  /// links: a folder only if it is empty. Returns what could not be
  /// removed; empty when everything was.
  Future<List<String>> removeCreated() async {
    final List<String> left = <String>[];
    for (final String path in _created.reversed) {
      final String target = _in(destination, path);
      try {
        switch (await FileSystemEntity.type(target, followLinks: false)) {
          case FileSystemEntityType.notFound:
            break;
          case FileSystemEntityType.directory:
            await Directory(target).delete();
          case FileSystemEntityType.link:
            await Link(target).delete();
          default:
            await File(target).delete();
        }
      } on FileSystemException {
        left.add(path);
      }
    }
    _created.clear();
    return left;
  }

  Future<void> _guard(String path, Future<void> Function() step) async {
    try {
      await step();
    } on FileSystemException catch (error) {
      if (_alreadyExists(error.osError?.errorCode)) {
        // An exclusive create lost to something that appeared meanwhile.
        throw CopyConflict(path);
      }
      throw CopyEntryFailed(
        path,
        classifyFileFailure(error),
        describeFileFailure(error),
      );
    }
  }

  static Future<void> _mustBeFree(String path, String target) async {
    if (await FileSystemEntity.type(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw CopyConflict(path);
    }
  }
}

/// ERROR_FILE_EXISTS and ERROR_ALREADY_EXISTS on Windows, EEXIST elsewhere.
bool _alreadyExists(int? code) =>
    Platform.isWindows ? code == 80 || code == 183 : code == 17;

String _in(String root, String relative) =>
    p.joinAll(<String>[root, ...relative.split('/')]);

final class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
