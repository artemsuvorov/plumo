import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/data/win32_known_folders.dart';
import 'package:plumo/features/data_root/domain/known_folders.dart';

/// HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND), as a signed 32-bit value.
const int _fileNotFound = 0x80070002 - 0x100000000;

/// Stands in for SHGetKnownFolderPath and CoTaskMemFree, and records what
/// was asked and freed. The "Windows" memory comes from malloc, so the
/// fake free can release it and the test can see every free.
final class _FakeShell {
  _FakeShell({this.result = 0, this.path});

  final int result;

  /// What Windows writes to `*ppszPath`, or null for a null pointer.
  final String? path;

  final List<List<int>> guids = <List<int>>[];
  final List<int> flags = <int>[];
  final List<int> handed = <int>[];
  final List<int> freed = <int>[];

  int getPath(
    Pointer<Void> folderId,
    int flag,
    int token,
    Pointer<Pointer<Utf16>> out,
  ) {
    guids.add(folderId.cast<Uint8>().asTypedList(16).toList());
    flags.add(flag);
    expect(token, 0, reason: 'the current user');
    final Pointer<Utf16> memory = path == null
        ? nullptr
        : path!.toNativeUtf16(allocator: malloc);
    handed.add(memory.address);
    out.value = memory;
    return result;
  }

  void free(Pointer<Void> memory) {
    freed.add(memory.address);
    if (memory != nullptr) {
      malloc.free(memory);
    }
  }

  Win32KnownFolders folders() => Win32KnownFolders(getPath, free);
}

void main() {
  group('over stand-in native functions', () {
    test('passes the GUID in Windows layout and no create flag', () {
      final _FakeShell shell = _FakeShell(path: r'C:\Users\T\AppData\Local');
      shell.folders().lookup(KnownFolder.localAppData);
      shell.folders().lookup(KnownFolder.roamingAppData);
      // F1B32785-6FBA-4FCF-9D55-7B8E7F157091, little-endian first fields.
      expect(shell.guids[0], <int>[
        0x85, 0x27, 0xB3, 0xF1, 0xBA, 0x6F, 0xCF, 0x4F, //
        0x9D, 0x55, 0x7B, 0x8E, 0x7F, 0x15, 0x70, 0x91,
      ]);
      // 3EB685DB-65F9-4CF6-A03A-E3EF65729F3D.
      expect(shell.guids[1], <int>[
        0xDB, 0x85, 0xB6, 0x3E, 0xF9, 0x65, 0xF6, 0x4C, //
        0xA0, 0x3A, 0xE3, 0xEF, 0x65, 0x72, 0x9F, 0x3D,
      ]);
      // KF_FLAG_DEFAULT; KF_FLAG_CREATE (0x8000) is never set.
      expect(shell.flags, <int>[0, 0]);
    });

    test('returns the path and frees it once', () {
      const String path =
          r'D:\Profiles\'
          '\u{41F}\u{1D49C}'
          r'\AppData\Local';
      final _FakeShell shell = _FakeShell(path: path);
      final KnownFolderLookup result = shell.folders().lookup(
        KnownFolder.localAppData,
      );
      expect(result, isA<KnownFolderFound>());
      expect((result as KnownFolderFound).path, path);
      expect(result.folder, KnownFolder.localAppData);
      expect(shell.freed, shell.handed, reason: 'the returned memory, once');
    });

    test('a failing HRESULT is reported, and the memory still freed', () {
      final _FakeShell shell = _FakeShell(
        result: _fileNotFound,
        path: r'C:\half',
      );
      final KnownFolderLookup result = shell.folders().lookup(
        KnownFolder.roamingAppData,
      );
      expect(result, isA<KnownFolderUnavailable>());
      expect((result as KnownFolderUnavailable).reason, contains('0x80070002'));
      expect(result.folder, KnownFolder.roamingAppData);
      expect(shell.freed, shell.handed);
    });

    test('a null, empty, or relative path is unavailable', () {
      for (final _FakeShell shell in <_FakeShell>[
        _FakeShell(),
        _FakeShell(path: ''),
        _FakeShell(path: r'AppData\Local'),
      ]) {
        expect(
          shell.folders().lookup(KnownFolder.localAppData),
          isA<KnownFolderUnavailable>(),
          reason: '${shell.path}',
        );
        expect(shell.freed, shell.handed, reason: '${shell.path}');
      }
    });

    test('a malformed GUID is refused before Windows is called', () {
      final _FakeShell shell = _FakeShell(path: r'C:\x');
      expect(
        () => shell.folders().lookupId(KnownFolder.localAppData, 'not-a-guid'),
        throwsArgumentError,
      );
      expect(shell.handed, isEmpty);
    });
  });

  group('on Windows itself (read-only)', () {
    final bool windows = Platform.isWindows;

    test('both folders resolve to absolute, existing folders', () {
      final Win32KnownFolders folders = Win32KnownFolders.forPlatform()!;
      for (final KnownFolder folder in KnownFolder.values) {
        final KnownFolderLookup result = folders.lookup(folder);
        expect(result, isA<KnownFolderFound>(), reason: '$result');
        final String path = (result as KnownFolderFound).path;
        expect(p.windows.isAbsolute(path), isTrue, reason: path);
        // Only checked for existence: nothing is read or written there.
        expect(Directory(path).existsSync(), isTrue, reason: path);
      }
    }, skip: windows ? false : 'Windows only');

    test('an ID Windows does not know is unavailable, not guessed', () {
      final KnownFolderLookup result = Win32KnownFolders.system().lookupId(
        KnownFolder.localAppData,
        '00000000-0000-0000-0000-000000000001',
      );
      expect(result, isA<KnownFolderUnavailable>());
      expect((result as KnownFolderUnavailable).reason, contains('HRESULT'));
    }, skip: windows ? false : 'Windows only');

    test('there are no known folders on other platforms', () {
      expect(Win32KnownFolders.forPlatform(), isNull);
    }, skip: windows ? 'not on Windows' : false);
  });
}
