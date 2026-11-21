import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

/// Makes the entries of [directory] durable: a file just renamed into it
/// survives a power loss, not only a crash. Throws [FileSystemException]
/// when it cannot.
typedef DirectorySync = Future<void> Function(Directory directory);

/// The directory sync of this platform, or null where none is used
/// (ADR-013, section 10).
///
/// - Android: `fsync` on the directory, the documented Linux way.
/// - Windows: none. Windows documents no user-mode way to make a rename
///   durable short of flushing the whole volume, so the guarantee there
///   is scoped to crashes and termination, not power loss.
///
/// The sync is a blocking system call, so it runs on a short-lived
/// isolate; it is still awaited, and its failure still reaches the caller.
DirectorySync? platformDirectorySync() =>
    Platform.isAndroid ? _syncDirectoryOffUi : null;

Future<void> _syncDirectoryOffUi(Directory directory) =>
    Isolate.run(() => syncDirectoryPosix(directory), debugName: 'fsync');

typedef _OpenC = Int32 Function(Pointer<Uint8> path, Int32 flags);
typedef _OpenD = int Function(Pointer<Uint8> path, int flags);
typedef _FdC = Int32 Function(Int32 fd);
typedef _FdD = int Function(int fd);
typedef _MallocC = Pointer<Uint8> Function(IntPtr size);
typedef _MallocD = Pointer<Uint8> Function(int size);
typedef _FreeC = Void Function(Pointer<Uint8> pointer);
typedef _FreeD = void Function(Pointer<Uint8> pointer);
typedef _ErrnoC = Pointer<Int32> Function();
typedef _ErrnoD = Pointer<Int32> Function();

/// `open(path, O_RDONLY)`, `fsync`, `close` from the C library. Opening a
/// directory read-only is allowed on Linux and is how its entries are
/// synced. Runs on the calling isolate; it is one quick system call.
Future<void> syncDirectoryPosix(Directory directory) async {
  final DynamicLibrary libc = DynamicLibrary.open(
    Platform.isAndroid ? 'libc.so' : 'libc.so.6',
  );
  final _OpenD open = libc.lookupFunction<_OpenC, _OpenD>('open');
  final _FdD fsync = libc.lookupFunction<_FdC, _FdD>('fsync');
  final _FdD close = libc.lookupFunction<_FdC, _FdD>('close');
  final _MallocD malloc = libc.lookupFunction<_MallocC, _MallocD>('malloc');
  final _FreeD free = libc.lookupFunction<_FreeC, _FreeD>('free');
  final _ErrnoD errno = libc.lookupFunction<_ErrnoC, _ErrnoD>(
    Platform.isAndroid ? '__errno' : '__errno_location',
  );

  final List<int> path = utf8.encode(directory.path);
  final Pointer<Uint8> cPath = malloc(path.length + 1);
  if (cPath == nullptr) {
    throw FileSystemException('Out of memory', directory.path);
  }
  try {
    cPath.asTypedList(path.length + 1)
      ..setAll(0, path)
      ..[path.length] = 0;
    const int readOnly = 0;
    final int fd = open(cPath, readOnly);
    if (fd < 0) {
      throw FileSystemException(
        'Cannot open the folder to sync it',
        directory.path,
        OSError('', errno().value),
      );
    }
    try {
      if (fsync(fd) != 0) {
        throw FileSystemException(
          'Cannot sync the folder',
          directory.path,
          OSError('', errno().value),
        );
      }
    } finally {
      close(fd);
    }
  } finally {
    free(cPath);
  }
}
