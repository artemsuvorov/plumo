import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../../core/atomic_file.dart';
import '../domain/vault_path.dart';
import '../domain/vault_storage.dart';

/// [VaultStorage] over an ordinary directory, used on Windows and for
/// Android app-private vaults (ADR-007).
///
/// Symbolic links (and Windows junctions) below the root are never followed;
/// operations that would pass through one fail with [UnsupportedEntry]. The
/// root itself may be a link, because the user chose it.
///
/// Mutations are not serialized here; callers go through
/// `SerializedVaultStorage`, which owns the vault's write queue.
class LocalVaultStorage implements VaultStorage {
  LocalVaultStorage(String rootPath, {this.blocking = false})
    : _root = p.normalize(p.absolute(rootPath));

  final String _root;

  /// Whether reads (checks, listing, metadata, file contents) block the
  /// calling isolate instead of going through the I/O thread pool. Only
  /// for a background isolate whose job is reading the vault, the index:
  /// there it was about a hundred times faster on Android (M4 slice 3
  /// timings), and blocking holds up nothing else. The same checks run.
  final bool blocking;

  String _absolute(VaultPath path) =>
      path.isRoot ? _root : p.joinAll(<String>[_root, ...path.segments]);

  @override
  Future<void> checkAccess() async {
    await _ensureRoot();
    try {
      await Directory(_root).list().isEmpty;
    } on FileSystemException catch (error) {
      throw VaultUnavailable(error.message);
    }
  }

  @override
  Future<List<VaultEntry>> list(VaultPath directory) {
    return _guard(directory, () async {
      await _expectKind(directory, VaultEntryKind.directory);
      final List<VaultEntry> entries = <VaultEntry>[];
      final Directory folder = Directory(_absolute(directory));
      await for (final FileSystemEntity entity
          in blocking
              ? Stream<FileSystemEntity>.fromIterable(
                  folder.listSync(followLinks: false),
                )
              : folder.list(followLinks: false)) {
        final String name = p.basename(entity.path);
        if (VaultPath.segmentProblem(name) != null) {
          // Names the app cannot address portably (for example containing
          // ':') are left alone rather than half-supported.
          continue;
        }
        final VaultPath child = directory.child(name);
        if (entity is Directory) {
          entries.add(await _entry(child, VaultEntryKind.directory));
        } else if (entity is File) {
          entries.add(await _entry(child, VaultEntryKind.file));
        }
        // Links and special files are not listed.
      }
      return entries;
    });
  }

  @override
  Future<VaultEntry?> stat(VaultPath path) {
    return _guard(path, () async {
      await _ensureNoLinksAbove(path);
      return switch (await _type(path)) {
        FileSystemEntityType.notFound => null,
        FileSystemEntityType.directory => _entry(
          path,
          VaultEntryKind.directory,
        ),
        FileSystemEntityType.file => _entry(path, VaultEntryKind.file),
        _ => throw UnsupportedEntry(path),
      };
    });
  }

  @override
  Future<Uint8List> readBytes(VaultPath file) {
    return _guard(file, () async {
      await _expectKind(file, VaultEntryKind.file);
      final File target = File(_absolute(file));
      return blocking ? target.readAsBytesSync() : target.readAsBytes();
    });
  }

  @override
  Future<String> readText(VaultPath file) async {
    final Uint8List bytes = await readBytes(file);
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw InvalidTextEncoding(file);
    }
  }

  @override
  Future<void> writeBytes(
    VaultPath file,
    List<int> bytes, {
    bool overwrite = true,
  }) {
    return _guard(file, () async {
      if (file.isRoot) {
        throw InvalidOperation(file, 'the vault root is not a file');
      }
      await _expectKind(file.parent, VaultEntryKind.directory);
      switch (await _type(file)) {
        case FileSystemEntityType.notFound:
          break;
        case FileSystemEntityType.file:
          if (!overwrite) {
            throw EntryAlreadyExists(file);
          }
        case FileSystemEntityType.directory:
          throw WrongEntryKind(file, VaultEntryKind.file);
        default:
          throw UnsupportedEntry(file);
      }
      await writeFileAtomically(File(_absolute(file)), bytes);
    });
  }

  @override
  Future<void> writeText(VaultPath file, String text, {bool overwrite = true}) {
    return writeBytes(file, utf8.encode(text), overwrite: overwrite);
  }

  @override
  Future<void> createDirectory(VaultPath directory) {
    return _guard(directory, () async {
      if (directory.isRoot) {
        throw InvalidOperation(directory, 'the vault root already exists');
      }
      await _expectKind(directory.parent, VaultEntryKind.directory);
      if (await _type(directory) != FileSystemEntityType.notFound) {
        throw EntryAlreadyExists(directory);
      }
      await Directory(_absolute(directory)).create();
    });
  }

  @override
  Future<void> move(VaultPath from, VaultPath to) {
    return _guard(from, () async {
      if (from.isRoot || to.isRoot) {
        throw InvalidOperation(from, 'the vault root cannot be moved');
      }
      if (from == to) {
        return;
      }
      if (to.isWithin(from)) {
        throw InvalidOperation(from, 'a folder cannot move into itself');
      }
      await _ensureNoLinksAbove(from);
      final FileSystemEntityType kind = await _type(from);
      if (kind == FileSystemEntityType.notFound) {
        throw EntryNotFound(from);
      }
      if (kind != FileSystemEntityType.file &&
          kind != FileSystemEntityType.directory) {
        throw UnsupportedEntry(from);
      }
      await _expectKind(to.parent, VaultEntryKind.directory);

      final bool caseOnly =
          from.parent == to.parent &&
          from.name.toLowerCase() == to.name.toLowerCase();
      if (await _type(to) != FileSystemEntityType.notFound) {
        // On a case-insensitive filesystem `a.md` -> `A.md` finds the source
        // itself at the target; only an entry with exactly the target name
        // is a real collision.
        if (!caseOnly || await _exactNameExists(to)) {
          throw EntryAlreadyExists(to);
        }
      }

      if (caseOnly) {
        // Two steps, because a direct case-only rename is not reliable on
        // every platform API.
        final VaultPath step = from.parent.child(
          '${from.name}$atomicWriteTempSuffix',
        );
        if (await _type(step) != FileSystemEntityType.notFound) {
          throw EntryAlreadyExists(step);
        }
        await _rename(from, step, kind);
        await _rename(step, to, kind);
      } else {
        await _rename(from, to, kind);
      }
    });
  }

  @override
  Future<void> delete(VaultPath path, {bool recursive = false}) {
    return _guard(path, () async {
      if (path.isRoot) {
        throw InvalidOperation(path, 'the vault root cannot be deleted');
      }
      await _ensureNoLinksAbove(path);
      switch (await _type(path)) {
        case FileSystemEntityType.notFound:
          throw EntryNotFound(path);
        case FileSystemEntityType.file:
          await File(_absolute(path)).delete();
        case FileSystemEntityType.directory:
          final Directory directory = Directory(_absolute(path));
          if (!recursive && !await directory.list().isEmpty) {
            throw DirectoryNotEmpty(path);
          }
          await directory.delete(recursive: recursive);
        default:
          throw UnsupportedEntry(path);
      }
    });
  }

  Future<void> _rename(
    VaultPath from,
    VaultPath to,
    FileSystemEntityType kind,
  ) async {
    final String target = _absolute(to);
    if (kind == FileSystemEntityType.directory) {
      await Directory(_absolute(from)).rename(target);
    } else {
      await File(_absolute(from)).rename(target);
    }
  }

  Future<bool> _exactNameExists(VaultPath path) async {
    await for (final FileSystemEntity entity in Directory(
      _absolute(path.parent),
    ).list(followLinks: false)) {
      if (p.basename(entity.path) == path.name) {
        return true;
      }
    }
    return false;
  }

  Future<VaultEntry> _entry(VaultPath path, VaultEntryKind kind) async {
    final FileStat stat = blocking
        ? FileStat.statSync(_absolute(path))
        : await FileStat.stat(_absolute(path));
    return VaultEntry(
      path: path,
      kind: kind,
      size: kind == VaultEntryKind.file ? stat.size : 0,
      modified: stat.modified,
    );
  }

  Future<FileSystemEntityType> _type(VaultPath path) async => blocking
      ? FileSystemEntity.typeSync(_absolute(path), followLinks: false)
      : FileSystemEntity.type(_absolute(path), followLinks: false);

  Future<void> _ensureRoot() async {
    final FileSystemEntityType type = blocking
        ? FileSystemEntity.typeSync(_root)
        : await FileSystemEntity.type(_root);
    if (type != FileSystemEntityType.directory) {
      throw const VaultUnavailable();
    }
  }

  /// Fails if any existing folder between the root and [path] (exclusive) is
  /// a link, so no operation can escape the vault through one.
  Future<void> _ensureNoLinksAbove(VaultPath path) async {
    VaultPath current = VaultPath.root;
    for (int i = 0; i < path.segments.length - 1; i++) {
      current = current.child(path.segments[i]);
      final FileSystemEntityType type = await _type(current);
      if (type == FileSystemEntityType.notFound) {
        return;
      }
      if (type != FileSystemEntityType.directory) {
        throw type == FileSystemEntityType.file
            ? WrongEntryKind(current, VaultEntryKind.directory)
            : UnsupportedEntry(current);
      }
    }
  }

  Future<void> _expectKind(VaultPath path, VaultEntryKind expected) async {
    await _ensureNoLinksAbove(path);
    if (path.isRoot) {
      return;
    }
    final FileSystemEntityType type = await _type(path);
    final FileSystemEntityType wanted = expected == VaultEntryKind.directory
        ? FileSystemEntityType.directory
        : FileSystemEntityType.file;
    if (type == wanted) {
      return;
    }
    throw switch (type) {
      FileSystemEntityType.notFound => EntryNotFound(path),
      FileSystemEntityType.file ||
      FileSystemEntityType.directory => WrongEntryKind(path, expected),
      _ => UnsupportedEntry(path),
    };
  }

  /// Runs [operation] after checking the root, and turns platform errors into
  /// [StorageFailure]s. A root that vanished mid-operation is reported as
  /// [VaultUnavailable], never as a missing entry.
  Future<T> _guard<T>(VaultPath path, Future<T> Function() operation) async {
    await _ensureRoot();
    try {
      return await operation();
    } on StorageFailure catch (failure) {
      if (failure is EntryNotFound) {
        await _ensureRoot();
      }
      rethrow;
    } on FileSystemException catch (error) {
      await _ensureRoot();
      final String detail = error.osError == null
          ? error.message
          : '${error.message} (${error.osError!.message})';
      throw StorageIoFailure(path, detail);
    }
  }
}
