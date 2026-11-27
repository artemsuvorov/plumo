/// What a failed file operation means for moving a data root (ADR-016,
/// section 7), from the operating system's error code. The move reports
/// the kind in plain terms and keeps the original in use whatever it is.
library;

import 'dart:io';

/// Why a file operation failed, as far as a move needs to know.
enum FileFailureKind {
  /// The drive is full.
  diskFull,

  /// Access was denied, or the file or drive is read-only.
  permissionDenied,

  /// Another program has the file open or locked.
  locked,

  /// A path is longer than the system or a component allows.
  pathTooLong,

  /// The file, folder, or drive is not there (any more).
  missing,

  /// Anything else.
  other,
}

/// The kind of [error], from its OS error code.
FileFailureKind classifyFileFailure(FileSystemException error) {
  final int? code = error.osError?.errorCode;
  if (code == null) {
    return FileFailureKind.other;
  }
  if (Platform.isWindows) {
    return switch (code) {
      // ERROR_HANDLE_DISK_FULL, ERROR_DISK_FULL, ERROR_DISK_QUOTA_EXCEEDED.
      39 || 112 || 1295 => FileFailureKind.diskFull,
      // ERROR_ACCESS_DENIED, ERROR_WRITE_PROTECT, ERROR_PRIVILEGE_NOT_HELD.
      5 || 19 || 1314 => FileFailureKind.permissionDenied,
      // ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION,
      // ERROR_USER_MAPPED_FILE.
      32 || 33 || 1224 => FileFailureKind.locked,
      // ERROR_FILENAME_EXCED_RANGE, ERROR_BUFFER_OVERFLOW.
      206 || 111 => FileFailureKind.pathTooLong,
      // FILE_NOT_FOUND, PATH_NOT_FOUND, INVALID_DRIVE, NOT_READY,
      // BAD_NETPATH, BAD_NET_NAME, DEVICE_NOT_CONNECTED.
      2 || 3 || 15 || 21 || 53 || 67 || 1167 => FileFailureKind.missing,
      _ => FileFailureKind.other,
    };
  }
  return switch (code) {
    // ENOSPC, EDQUOT (Linux).
    28 || 122 => FileFailureKind.diskFull,
    // EPERM, EACCES, EROFS.
    1 || 13 || 30 => FileFailureKind.permissionDenied,
    // EAGAIN, ETXTBSY.
    11 || 26 => FileFailureKind.locked,
    // ENAMETOOLONG.
    36 => FileFailureKind.pathTooLong,
    // ENOENT, ENOTDIR.
    2 || 20 => FileFailureKind.missing,
    _ => FileFailureKind.other,
  };
}

/// [error] for diagnostics, not for the user.
String describeFileFailure(FileSystemException error) {
  final OSError? os = error.osError;
  final String where = error.path == null ? '' : ' (${error.path})';
  return os == null
      ? '${error.message}$where'
      : '${error.message}$where: ${os.errorCode} ${os.message.trim()}';
}
