/// What a move's destination checks need to know about the drive a folder
/// is on (ADR-016, section 7, step 0), behind an interface so the checks
/// can be tested without real drives.
library;

/// The kind of drive, as Windows reports it.
enum DriveKind {
  /// A fixed local disk.
  fixed,

  /// A removable drive, such as a USB stick or an SD card.
  removable,

  /// A network share or a mapped network drive.
  network,

  /// A CD, DVD, or other optical drive.
  optical,

  /// A RAM disk, emptied when the computer restarts.
  ramDisk,

  /// No drive is there, or Windows could not tell.
  unknown,
}

/// A drive's kind, file system, and free space.
final class VolumeFacts {
  const VolumeFacts({
    required this.kind,
    required this.fileSystem,
    required this.freeBytes,
  });

  final DriveKind kind;

  /// The file system's name, such as `NTFS`, `ReFS`, `FAT32`, or `exFAT`;
  /// null if it could not be read.
  final String? fileSystem;

  /// The bytes this user may still write there; null if unknown.
  final int? freeBytes;

  /// Whether the file system is FAT32 or exFAT: no permissions, no
  /// journal, and on FAT32 no file over 4 GiB.
  bool get isFat {
    final String name = (fileSystem ?? '').toUpperCase();
    return name == 'FAT' || name == 'FAT32' || name == 'EXFAT';
  }

  @override
  String toString() => 'VolumeFacts($kind, $fileSystem, $freeBytes free)';
}

/// Tells what drive a folder is on.
abstract interface class VolumeInspector {
  /// The facts of the drive that holds [folder], an existing folder.
  Future<VolumeFacts> inspect(String folder);
}
