/// Windows known folders through `SHGetKnownFolderPath` (shell32), as the
/// owner decided for the data root (2026-11-28): the shell's own answer,
/// which follows folder redirection, and never environment variables,
/// which can be overridden.
///
/// Nothing is created: the flags are `KF_FLAG_DEFAULT`, never
/// `KF_FLAG_CREATE`. With them Windows also checks that the folder is
/// there and fails if it is not, which is reported, never guessed around.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../domain/known_folders.dart';

/// A GUID as Windows lays it out (`GUID` in guiddef.h).
final class _Guid extends Struct {
  @Uint32()
  external int data1;

  @Uint16()
  external int data2;

  @Uint16()
  external int data3;

  @Array<Uint8>(8)
  external Array<Uint8> data4;
}

/// `HRESULT SHGetKnownFolderPath(REFKNOWNFOLDERID rfid, DWORD dwFlags,
/// HANDLE hToken, PWSTR *ppszPath)`. The GUID is passed as an untyped
/// pointer so that tests can stand in for the native function.
typedef GetKnownFolderPath = int Function(
  Pointer<Void> folderId,
  int flags,
  int token,
  Pointer<Pointer<Utf16>> path,
);

/// `void CoTaskMemFree(LPVOID pv)`, which frees the path Windows returned.
typedef FreeTaskMemory = void Function(Pointer<Void> memory);

typedef _GetKnownFolderPathC = Int32 Function(
  Pointer<Void> folderId,
  Uint32 flags,
  IntPtr token,
  Pointer<Pointer<Utf16>> path,
);
typedef _CoTaskMemFreeC = Void Function(Pointer<Void> memory);

/// `KF_FLAG_DEFAULT`: no `KF_FLAG_CREATE`, and the folder's existence is
/// verified.
const int _kfFlagDefault = 0;

/// The current user (`hToken = NULL`).
const int _currentUser = 0;

/// The known-folder IDs (KnownFolders.h).
const Map<KnownFolder, String> knownFolderIds = <KnownFolder, String>{
  KnownFolder.localAppData: 'F1B32785-6FBA-4FCF-9D55-7B8E7F157091',
  KnownFolder.roamingAppData: '3EB685DB-65F9-4CF6-A03A-E3EF65729F3D',
};

/// [KnownFolders] answered by Windows.
final class Win32KnownFolders implements KnownFolders {
  /// Over [getKnownFolderPath] and [freeTaskMemory]; tests pass their own.
  Win32KnownFolders(this._getPath, this._free);

  /// Over shell32 and ole32.
  factory Win32KnownFolders.system() {
    final DynamicLibrary shell32 = DynamicLibrary.open('shell32.dll');
    final DynamicLibrary ole32 = DynamicLibrary.open('ole32.dll');
    return Win32KnownFolders(
      shell32.lookupFunction<_GetKnownFolderPathC, GetKnownFolderPath>(
        'SHGetKnownFolderPath',
      ),
      ole32.lookupFunction<_CoTaskMemFreeC, FreeTaskMemory>('CoTaskMemFree'),
    );
  }

  /// Windows' known folders, or null on another platform. Android keeps
  /// its app-private directories (ADR-016, section 2).
  static Win32KnownFolders? forPlatform() =>
      Platform.isWindows ? Win32KnownFolders.system() : null;

  final GetKnownFolderPath _getPath;
  final FreeTaskMemory _free;

  @override
  KnownFolderLookup lookup(KnownFolder folder) =>
      lookupId(folder, knownFolderIds[folder]!);

  /// Looks up the folder with the known-folder ID [id], reported as
  /// [folder]. For tests of IDs Windows does not know.
  KnownFolderLookup lookupId(KnownFolder folder, String id) {
    final Pointer<_Guid> guid = calloc<_Guid>();
    final Pointer<Pointer<Utf16>> out = calloc<Pointer<Utf16>>();
    try {
      _fill(guid.ref, id);
      final int result = _getPath(
        guid.cast(),
        _kfFlagDefault,
        _currentUser,
        out,
      );
      final Pointer<Utf16> path = out.value;
      try {
        if (result != 0) {
          return KnownFolderUnavailable(
            folder,
            'SHGetKnownFolderPath failed with HRESULT '
            '0x${(result & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0')}',
          );
        }
        if (path == nullptr) {
          return KnownFolderUnavailable(folder, 'no path returned');
        }
        final String text = path.toDartString();
        if (text.isEmpty || !p.windows.isAbsolute(text)) {
          return KnownFolderUnavailable(folder, 'not an absolute path');
        }
        return KnownFolderFound(folder, text);
      } finally {
        // The caller frees the path whether or not the call succeeded
        // (Microsoft's documentation); CoTaskMemFree accepts null.
        _free(path.cast());
      }
    } finally {
      calloc.free(guid);
      calloc.free(out);
    }
  }

  /// [guid] from its registry form, `XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX`.
  static void _fill(_Guid guid, String id) {
    final List<String> parts = id.split('-');
    if (parts.length != 5 ||
        parts[0].length != 8 ||
        parts[1].length != 4 ||
        parts[2].length != 4 ||
        parts[3].length != 4 ||
        parts[4].length != 12) {
      throw ArgumentError.value(id, 'id', 'not a GUID');
    }
    guid
      ..data1 = int.parse(parts[0], radix: 16)
      ..data2 = int.parse(parts[1], radix: 16)
      ..data3 = int.parse(parts[2], radix: 16);
    final String tail = parts[3] + parts[4];
    for (int i = 0; i < 8; i++) {
      guid.data4[i] = int.parse(tail.substring(i * 2, i * 2 + 2), radix: 16);
    }
  }
}
