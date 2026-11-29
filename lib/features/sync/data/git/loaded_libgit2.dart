/// The libgit2 binary this process actually loaded, and the hosted-sync
/// gate on Windows (owner, 2026-11-29; ADR-014, section 8).
///
/// On Windows, hosted remotes are reached only through Plumo's own build
/// of libgit2, whose WinHTTP transport honors the timeouts (M6, slice 2).
/// The check hashes the module the process loaded, found from the loaded
/// module itself, never from a path it assumes. It is a compatibility
/// check, not a security boundary: it makes sure that what runs is the
/// build whose timeouts were validated, and does not defend against anyone
/// who can replace files beside the executable.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:git2dart/git2dart.dart' as g2;

import '../../domain/hosted_transport.dart';

/// The SHA-256 of Plumo's Windows libgit2 build, as recorded in
/// `native/libgit2-windows/libgit2.dll.sha256`. A test keeps the two the
/// same.
const String plumoWindowsLibgit2Sha256 =
    '9266b107a1c182d34be1adcba5731c03139e9a265ab17d3beeacd40d780d8541';

typedef _GetModuleHandleNative = Pointer<Void> Function(Pointer<Utf16>);
typedef _GetModuleHandle = Pointer<Void> Function(Pointer<Utf16>);
typedef _GetModuleFileNameNative = Uint32 Function(
  Pointer<Void>,
  Pointer<Utf16>,
  Uint32,
);
typedef _GetModuleFileName = int Function(Pointer<Void>, Pointer<Utf16>, int);

/// The file of the `libgit2.dll` module loaded in this process, on
/// Windows; null when none is loaded. Loading git2dart first (for example
/// through `g2.Libgit2.version`) is the caller's choice.
String? loadedLibgit2Path() {
  final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
  final _GetModuleHandle handleOf = kernel32
      .lookupFunction<_GetModuleHandleNative, _GetModuleHandle>(
        'GetModuleHandleW',
      );
  final _GetModuleFileName fileOf = kernel32
      .lookupFunction<_GetModuleFileNameNative, _GetModuleFileName>(
        'GetModuleFileNameW',
      );
  return using((Arena arena) {
    final Pointer<Void> module = handleOf(
      'libgit2.dll'.toNativeUtf16(allocator: arena),
    );
    if (module == nullptr) {
      return null;
    }
    const int capacity = 32768; // The longest path Windows returns.
    final Pointer<Utf16> buffer = arena<Uint16>(capacity).cast<Utf16>();
    final int length = fileOf(module, buffer, capacity);
    return length == 0 ? null : buffer.toDartString(length: length);
  });
}

/// Decides [HostedTransport] from a loaded module's [path] and its bytes'
/// hash. Pure, so the decision is tested without swapping DLLs.
HostedTransport hostedTransportFor({
  required String? path,
  required String? sha256Hex,
}) {
  if (path == null) {
    return const HostedTransportRefused(
      'The Git library is not loaded, so sync with GitHub is off on this '
      'installation.',
    );
  }
  if (sha256Hex == null) {
    return const HostedTransportRefused(
      "The Git library's file could not be read, so sync with GitHub is "
      'off on this installation.',
    );
  }
  if (sha256Hex.toLowerCase() != plumoWindowsLibgit2Sha256) {
    return const HostedTransportRefused(
      "This installation's Git library is not the one Plumo was tested "
      'with, so sync with GitHub is off. Reinstall Plumo to turn it on. '
      'Vaults synced with a folder on this device are not affected.',
    );
  }
  return const HostedTransportAllowed();
}

/// The gate for this process. Windows: the loaded libgit2 must be Plumo's
/// build. Other platforms load git2dart_binaries' own libgit2, which uses
/// its socket transport that honors the timeouts (M6, slice 2), and are
/// allowed. Runs off the UI isolate: loading the library and hashing it
/// take a moment. Never throws.
Future<HostedTransport> checkHostedTransport() async {
  if (!Platform.isWindows) {
    return const HostedTransportAllowed();
  }
  try {
    return await Isolate.run(() {
      // Loads the library as the app's Git adapter does.
      g2.Libgit2.version;
      final String? path = loadedLibgit2Path();
      String? hash;
      if (path != null) {
        try {
          hash = sha256.convert(File(path).readAsBytesSync()).toString();
        } on FileSystemException {
          hash = null;
        }
      }
      return hostedTransportFor(path: path, sha256Hex: hash);
    });
  } on Object {
    return const HostedTransportRefused(
      'The Git library could not be checked, so sync with GitHub is off on '
      'this installation.',
    );
  }
}
