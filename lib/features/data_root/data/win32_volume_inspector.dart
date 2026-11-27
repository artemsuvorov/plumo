/// [VolumeInspector] answered by Windows: `GetVolumePathNameW` finds the
/// drive or mount point that holds a folder, `GetDriveTypeW` its kind,
/// `GetVolumeInformationW` its file system, and `GetDiskFreeSpaceExW` the
/// space this user may still use. Nothing is created or changed.
///
/// The calls run on a short-lived isolate: an unresponsive drive can make
/// them block, and the UI must not.
library;

import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../domain/volume_facts.dart';

typedef _GetVolumePathNameC = Int32 Function(
  Pointer<Utf16> file,
  Pointer<Utf16> volume,
  Uint32 length,
);
typedef _GetVolumePathName = int Function(
  Pointer<Utf16> file,
  Pointer<Utf16> volume,
  int length,
);
typedef _GetDriveTypeC = Uint32 Function(Pointer<Utf16> root);
typedef _GetDriveType = int Function(Pointer<Utf16> root);
typedef _GetVolumeInformationC = Int32 Function(
  Pointer<Utf16> root,
  Pointer<Utf16> name,
  Uint32 nameLength,
  Pointer<Uint32> serial,
  Pointer<Uint32> maxComponent,
  Pointer<Uint32> flags,
  Pointer<Utf16> fileSystem,
  Uint32 fileSystemLength,
);
typedef _GetVolumeInformation = int Function(
  Pointer<Utf16> root,
  Pointer<Utf16> name,
  int nameLength,
  Pointer<Uint32> serial,
  Pointer<Uint32> maxComponent,
  Pointer<Uint32> flags,
  Pointer<Utf16> fileSystem,
  int fileSystemLength,
);
typedef _GetDiskFreeSpaceExC = Int32 Function(
  Pointer<Utf16> folder,
  Pointer<Uint64> freeToCaller,
  Pointer<Uint64> total,
  Pointer<Uint64> totalFree,
);
typedef _GetDiskFreeSpaceEx = int Function(
  Pointer<Utf16> folder,
  Pointer<Uint64> freeToCaller,
  Pointer<Uint64> total,
  Pointer<Uint64> totalFree,
);

/// Characters in each buffer; volume paths and file-system names are
/// short, and a longer one fails the call, which is reported.
const int _bufferLength = 1024;

final class Win32VolumeInspector implements VolumeInspector {
  const Win32VolumeInspector();

  @override
  Future<VolumeFacts> inspect(String folder) =>
      Isolate.run(() => inspectNow(folder), debugName: 'volume facts');

  /// [inspect] on the calling isolate.
  static VolumeFacts inspectNow(String folder) {
    final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
    final _GetVolumePathName volumePath = kernel32
        .lookupFunction<_GetVolumePathNameC, _GetVolumePathName>(
          'GetVolumePathNameW',
        );
    final _GetDriveType driveType = kernel32
        .lookupFunction<_GetDriveTypeC, _GetDriveType>('GetDriveTypeW');
    final _GetVolumeInformation volumeInformation = kernel32
        .lookupFunction<_GetVolumeInformationC, _GetVolumeInformation>(
          'GetVolumeInformationW',
        );
    final _GetDiskFreeSpaceEx freeSpace = kernel32
        .lookupFunction<_GetDiskFreeSpaceExC, _GetDiskFreeSpaceEx>(
          'GetDiskFreeSpaceExW',
        );

    return using((Arena arena) {
      final Pointer<Utf16> path = folder.toNativeUtf16(allocator: arena);
      final Pointer<Utf16> volume = arena<Uint16>(_bufferLength).cast();
      if (volumePath(path, volume, _bufferLength) == 0) {
        return const VolumeFacts(
          kind: DriveKind.unknown,
          fileSystem: null,
          freeBytes: null,
        );
      }
      final DriveKind kind = switch (driveType(volume)) {
        2 => DriveKind.removable, // DRIVE_REMOVABLE
        3 => DriveKind.fixed, // DRIVE_FIXED
        4 => DriveKind.network, // DRIVE_REMOTE
        5 => DriveKind.optical, // DRIVE_CDROM
        6 => DriveKind.ramDisk, // DRIVE_RAMDISK
        _ => DriveKind.unknown, // DRIVE_UNKNOWN, DRIVE_NO_ROOT_DIR
      };
      final Pointer<Utf16> fileSystem = arena<Uint16>(_bufferLength).cast();
      final bool hasFileSystem =
          volumeInformation(
            volume,
            nullptr,
            0,
            nullptr,
            nullptr,
            nullptr,
            fileSystem,
            _bufferLength,
          ) !=
          0;
      final Pointer<Uint64> free = arena<Uint64>();
      final bool hasFree = freeSpace(path, free, nullptr, nullptr) != 0;
      return VolumeFacts(
        kind: kind,
        fileSystem: hasFileSystem ? fileSystem.toDartString() : null,
        freeBytes: hasFree ? free.value : null,
      );
    });
  }
}
