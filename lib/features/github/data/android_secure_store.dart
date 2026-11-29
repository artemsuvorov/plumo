/// Android secure storage as a [SecureStore] (ADR-017, section 6):
/// flutter_secure_storage, whose values are encrypted with keys held in the
/// Android Keystore and kept in the app's private shared preferences,
/// outside every vault and the app's data areas. Auto Backup is disabled
/// (ADR-007), so nothing leaves the device.
///
/// It is Plumo's patched copy (third_party/flutter_secure_storage/PLUMO.md):
/// a write or delete returns only once Android committed it to disk, and a
/// failed commit is a [SecureStoreFailure], never success.
///
/// When the Keystore key is gone (for example after a restore without it),
/// the plugin resets its own entries (`resetOnError`), and reading finds
/// no record: Reconnect required, never a crash. Credentials can always be
/// obtained again; no user data is in them.
library;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/credential_store.dart';

final class AndroidSecureStore implements SecureStore {
  AndroidSecureStore()
    : _storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: 'plumo_credentials'),
      );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String name) async {
    try {
      return await _storage.read(key: name);
    } on PlatformException catch (e) {
      throw SecureStoreFailure('Secure storage could not read (${e.code})');
    }
  }

  @override
  Future<void> write(String name, String value) async {
    try {
      await _storage.write(key: name, value: value);
    } on PlatformException catch (e) {
      throw SecureStoreFailure('Secure storage could not write (${e.code})');
    }
  }

  @override
  Future<void> delete(String name) async {
    try {
      await _storage.delete(key: name);
    } on PlatformException catch (e) {
      throw SecureStoreFailure('Secure storage could not delete (${e.code})');
    }
  }
}
