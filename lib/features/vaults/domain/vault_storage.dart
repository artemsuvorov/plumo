import 'dart:typed_data';

import 'vault_path.dart';

/// File access inside one vault, addressed by [VaultPath] only.
///
/// Implementations never touch anything outside the vault root and report
/// problems as [StorageFailure]s. Writes replace files atomically: a reader
/// sees the old or the new content, never a partial file.
abstract interface class VaultStorage {
  /// Confirms that the vault root exists and can be read.
  ///
  /// Throws [VaultUnavailable] otherwise, so a missing vault is never shown
  /// as an empty one.
  Future<void> checkAccess();

  /// The files and folders directly inside [directory]. Symbolic links and
  /// other special entries are not listed.
  Future<List<VaultEntry>> list(VaultPath directory);

  /// The entry at [path], or null when nothing exists there.
  Future<VaultEntry?> stat(VaultPath path);

  Future<Uint8List> readBytes(VaultPath file);

  /// Reads [file] as UTF-8. Throws [InvalidTextEncoding] for bytes that are
  /// not valid UTF-8 instead of silently replacing them.
  Future<String> readText(VaultPath file);

  /// Creates or atomically replaces [file]. The parent folder must exist.
  /// With [overwrite] false, an existing file causes [EntryAlreadyExists].
  Future<void> writeBytes(VaultPath file, List<int> bytes, {bool overwrite});

  /// [writeBytes] with the UTF-8 encoding of [text], unchanged otherwise
  /// (line endings are written as given).
  Future<void> writeText(VaultPath file, String text, {bool overwrite});

  /// Creates one folder. The parent must exist and [directory] must not.
  Future<void> createDirectory(VaultPath directory);

  /// Renames or moves a file or folder. [to] must not exist, except when it
  /// differs from [from] only in letter case.
  Future<void> move(VaultPath from, VaultPath to);

  /// Deletes a file or folder. A non-empty folder needs [recursive].
  Future<void> delete(VaultPath path, {bool recursive});
}

enum VaultEntryKind { file, directory }

/// Metadata about one file or folder in a vault.
final class VaultEntry {
  const VaultEntry({
    required this.path,
    required this.kind,
    required this.size,
    required this.modified,
  });

  final VaultPath path;
  final VaultEntryKind kind;

  /// Size in bytes; 0 for folders.
  final int size;
  final DateTime modified;

  bool get isDirectory => kind == VaultEntryKind.directory;

  @override
  String toString() => 'VaultEntry(${kind.name} $path)';
}

/// A storage operation that failed for a reason the app can explain.
sealed class StorageFailure implements Exception {
  const StorageFailure(this.path);

  /// The vault path involved, when there is one.
  final VaultPath? path;

  String get message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The vault root is missing or cannot be read (deleted, moved, drive
/// removed, permission denied).
final class VaultUnavailable extends StorageFailure {
  const VaultUnavailable([this.detail]) : super(null);

  final String? detail;

  @override
  String get message => 'The vault folder is missing or cannot be read.';
}

final class EntryNotFound extends StorageFailure {
  const EntryNotFound(VaultPath super.path);

  @override
  String get message => 'Nothing exists at "$path".';
}

final class EntryAlreadyExists extends StorageFailure {
  const EntryAlreadyExists(VaultPath super.path);

  @override
  String get message => 'Something already exists at "$path".';
}

/// A file was expected and a folder found, or the other way round.
final class WrongEntryKind extends StorageFailure {
  const WrongEntryKind(VaultPath super.path, this.expected);

  final VaultEntryKind expected;

  @override
  String get message => '"$path" is not a ${expected.name}.';
}

final class DirectoryNotEmpty extends StorageFailure {
  const DirectoryNotEmpty(VaultPath super.path);

  @override
  String get message => 'The folder "$path" is not empty.';
}

/// A symbolic link or other special entry the app does not follow.
final class UnsupportedEntry extends StorageFailure {
  const UnsupportedEntry(VaultPath super.path);

  @override
  String get message => '"$path" is a link or special file.';
}

/// The operation itself is not allowed, such as moving a folder into itself
/// or deleting the vault root.
final class InvalidOperation extends StorageFailure {
  const InvalidOperation(VaultPath super.path, this.reason);

  final String reason;

  @override
  String get message => 'Cannot change "$path": $reason.';
}

final class InvalidTextEncoding extends StorageFailure {
  const InvalidTextEncoding(VaultPath super.path);

  @override
  String get message => '"$path" is not valid UTF-8 text.';
}

/// Any other I/O error, with the platform's description kept for diagnostics.
final class StorageIoFailure extends StorageFailure {
  const StorageIoFailure(super.path, this.detail);

  final String detail;

  @override
  String get message => 'Could not access "${path ?? ''}": $detail';
}
