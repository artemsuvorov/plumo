/// Windows Credential Manager as a [SecureStore] (owner, 2026-11-29;
/// ADR-017, section 6). Generic credentials, persisted with
/// `CRED_PERSIST_LOCAL_MACHINE`: they stay on this machine for this user
/// and never roam with a profile. Windows protects them with DPAPI.
///
/// A value is the credential's blob, as UTF-8. Values over
/// `CRED_MAX_CREDENTIAL_BLOB_SIZE` (2,560 bytes) are refused before any
/// write: never split, truncated, or written anywhere else. There is no
/// file or plaintext fallback.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../domain/credential_store.dart';

/// `FILETIME`.
final class _FileTime extends Struct {
  @Uint32()
  external int low;

  @Uint32()
  external int high;
}

/// `CREDENTIALW` (wincred.h).
final class _Credential extends Struct {
  @Uint32()
  external int flags;

  @Uint32()
  external int type;

  external Pointer<Utf16> targetName;
  external Pointer<Utf16> comment;
  external _FileTime lastWritten;

  @Uint32()
  external int credentialBlobSize;

  external Pointer<Uint8> credentialBlob;

  @Uint32()
  external int persist;

  @Uint32()
  external int attributeCount;

  external Pointer<Void> attributes;
  external Pointer<Utf16> targetAlias;
  external Pointer<Utf16> userName;
}

typedef _CredWriteC = Int32 Function(Pointer<_Credential>, Uint32);
typedef _CredWrite = int Function(Pointer<_Credential>, int);
typedef _CredReadC = Int32 Function(
  Pointer<Utf16>,
  Uint32,
  Uint32,
  Pointer<Pointer<_Credential>>,
);
typedef _CredRead = int Function(
  Pointer<Utf16>,
  int,
  int,
  Pointer<Pointer<_Credential>>,
);
typedef _CredDeleteC = Int32 Function(Pointer<Utf16>, Uint32, Uint32);
typedef _CredDelete = int Function(Pointer<Utf16>, int, int);
typedef _CredFreeC = Void Function(Pointer<Void>);
typedef _CredFree = void Function(Pointer<Void>);
typedef _GetLastErrorC = Uint32 Function();
typedef _GetLastError = int Function();

const int _credTypeGeneric = 1;
const int _credPersistLocalMachine = 2;
const int _errorNotFound = 1168;

/// `CRED_MAX_CREDENTIAL_BLOB_SIZE`: 5 * 512 bytes.
const int maxCredentialBlobBytes = 2560;

final class WindowsCredentialManager implements SecureStore {
  WindowsCredentialManager() {
    final DynamicLibrary advapi = DynamicLibrary.open('advapi32.dll');
    final DynamicLibrary kernel = DynamicLibrary.open('kernel32.dll');
    _write = advapi.lookupFunction<_CredWriteC, _CredWrite>('CredWriteW');
    _read = advapi.lookupFunction<_CredReadC, _CredRead>('CredReadW');
    _delete = advapi.lookupFunction<_CredDeleteC, _CredDelete>('CredDeleteW');
    _free = advapi.lookupFunction<_CredFreeC, _CredFree>('CredFree');
    _lastError = kernel.lookupFunction<_GetLastErrorC, _GetLastError>(
      'GetLastError',
    );
  }

  late final _CredWrite _write;
  late final _CredRead _read;
  late final _CredDelete _delete;
  late final _CredFree _free;
  late final _GetLastError _lastError;

  /// `CredWriteW` either replaces the credential or fails, with no
  /// in-memory copy that could diverge from what Windows stored.
  @override
  bool get writesUnconfirmed => false;

  @override
  Future<String?> read(String name) async => using((Arena arena) {
    final Pointer<Pointer<_Credential>> out = arena<Pointer<_Credential>>();
    if (_read(name.toNativeUtf16(allocator: arena), _credTypeGeneric, 0, out) ==
        0) {
      final int error = _lastError();
      if (error == _errorNotFound) {
        return null;
      }
      throw SecureStoreFailure('Credential Manager could not read ($error)');
    }
    final Pointer<_Credential> c = out.value;
    try {
      final int size = c.ref.credentialBlobSize;
      if (size == 0) {
        return '';
      }
      final Uint8List bytes = Uint8List.fromList(
        c.ref.credentialBlob.asTypedList(size),
      );
      try {
        return utf8.decode(bytes);
      } on FormatException {
        return null; // Not Plumo's text: counts as no record.
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    } finally {
      _free(c.cast());
    }
  });

  @override
  Future<void> write(String name, String value) async {
    final Uint8List bytes = Uint8List.fromList(utf8.encode(value));
    if (bytes.length > maxCredentialBlobBytes) {
      bytes.fillRange(0, bytes.length, 0);
      throw SecureStoreFailure(
        'The credential is ${bytes.length} bytes; Credential Manager holds '
        'at most $maxCredentialBlobBytes',
      );
    }
    using((Arena arena) {
      final Pointer<Uint8> blob = arena<Uint8>(
        bytes.isEmpty ? 1 : bytes.length,
      );
      blob.asTypedList(bytes.length).setAll(0, bytes);
      bytes.fillRange(0, bytes.length, 0);
      final Pointer<_Credential> c = arena<_Credential>();
      c.ref
        ..flags = 0
        ..type = _credTypeGeneric
        ..targetName = name.toNativeUtf16(allocator: arena)
        ..comment = nullptr
        ..credentialBlobSize = bytes.length
        ..credentialBlob = blob
        ..persist = _credPersistLocalMachine
        ..attributeCount = 0
        ..attributes = nullptr
        ..targetAlias = nullptr
        ..userName = 'Plumo'.toNativeUtf16(allocator: arena);
      c.ref.lastWritten
        ..low = 0
        ..high = 0;
      final int ok = _write(c, 0);
      final int error = ok == 0 ? _lastError() : 0;
      blob.asTypedList(bytes.length).fillRange(0, bytes.length, 0);
      if (ok == 0) {
        throw SecureStoreFailure('Credential Manager could not write ($error)');
      }
    });
  }

  @override
  Future<void> delete(String name) async => using((Arena arena) {
    if (_delete(name.toNativeUtf16(allocator: arena), _credTypeGeneric, 0) ==
        0) {
      final int error = _lastError();
      if (error != _errorNotFound) {
        throw SecureStoreFailure(
          'Credential Manager could not delete ($error)',
        );
      }
    }
  });

  /// How the entry [name] is persisted, for tests: 2 is
  /// `CRED_PERSIST_LOCAL_MACHINE`. Null when there is none.
  int? persistenceOf(String name) => using((Arena arena) {
    final Pointer<Pointer<_Credential>> out = arena<Pointer<_Credential>>();
    if (_read(name.toNativeUtf16(allocator: arena), _credTypeGeneric, 0, out) ==
        0) {
      return null;
    }
    try {
      return out.value.ref.persist;
    } finally {
      _free(out.value.cast());
    }
  });
}
