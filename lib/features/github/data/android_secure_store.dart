/// Android secure storage as a [SecureStore] (ADR-017, section 6):
/// flutter_secure_storage, whose values are encrypted with keys held in the
/// Android Keystore and kept in the app's private shared preferences,
/// outside every vault and the app's data areas. Auto Backup is disabled
/// (ADR-007), so nothing leaves the device.
///
/// It is Plumo's patched copy (third_party/flutter_secure_storage/PLUMO.md):
/// a write or delete returns only once Android confirmed that it reached the
/// disk. When Android does not confirm it, persistence is unconfirmed, not
/// known to have failed: the file may or may not hold the change, and the
/// plugin's in-memory preferences, shared by the whole process, already do.
/// So from then on this process reads and writes no credential at all, from
/// any instance, until the app restarts and reloads them from disk (owner,
/// 2026-11-29). Every call then fails with [SecureStoreUnconfirmed].
///
/// When the Keystore key is gone or a stored value cannot be decrypted, the
/// plugin resets its own entries (`resetOnError`), and reading finds no
/// record: Reconnect required, never a crash. Credentials can always be
/// obtained again; no user data is in them.
library;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/credential_store.dart';

final class AndroidSecureStore implements SecureStore {
  AndroidSecureStore()
    : _storage = const FlutterSecureStorage(aOptions: options);

  /// The plugin's options. `migrateWithBackup` stays off: the backup
  /// migration is outside Plumo's durable-commit patch (PLUMO.md), and a
  /// test keeps it off.
  static const AndroidOptions options = AndroidOptions(
    storageNamespace: 'plumo_credentials',
    migrateWithBackup: false,
  );

  /// The patch's marker for an unconfirmed commit (`DurableCommit`).
  static const String unconfirmedMarker = 'PLUMO_PERSISTENCE_UNCONFIRMED';

  final FlutterSecureStorage _storage;

  /// Process-wide, as the plugin's in-memory preferences are.
  static String? _unconfirmed;

  /// Whether an unconfirmed write has stopped credential storage in this
  /// process.
  static bool get stopped => _unconfirmed != null;

  Never _stopped() => throw SecureStoreUnconfirmed(
    'An earlier secure-storage write was not confirmed ($_unconfirmed). '
    'Plumo uses no stored GitHub connection until it restarts.',
  );

  Future<T> _call<T>(String what, Future<T> Function() call) async {
    if (_unconfirmed != null) {
      _stopped();
    }
    try {
      return await call();
    } on PlatformException catch (e) {
      // A read can write too: resetOnError deletes what cannot be
      // decrypted, and that deletion may be the unconfirmed commit. The
      // plugin sends the stack trace, causes included, as the details, so a
      // marker wrapped by another exception is found as well.
      if ('${e.message} ${e.details}'.contains(unconfirmedMarker)) {
        _unconfirmed = what;
        throw SecureStoreUnconfirmed(
          'Android did not confirm that a secure-storage $what reached the '
          'disk; it may or may not have been written. Plumo uses no stored '
          'GitHub connection until it restarts.',
        );
      }
      throw SecureStoreFailure('Secure storage could not $what (${e.code})');
    }
  }

  @override
  bool get writesUnconfirmed => stopped;

  @override
  Future<String?> read(String name) =>
      _call('read', () => _storage.read(key: name));

  @override
  Future<void> write(String name, String value) =>
      _call('write', () => _storage.write(key: name, value: value));

  @override
  Future<void> delete(String name) =>
      _call('delete', () => _storage.delete(key: name));
}
