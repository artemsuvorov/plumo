# Plumo's copy of flutter_secure_storage

This folder is **flutter_secure_storage 11.2.0** from pub.dev (BSD-3-Clause,
`LICENSE`), with one narrow Android patch. Plumo depends on it by path
(`pubspec.yaml`); the federated implementations it names
(`flutter_secure_storage_windows` and the others) still come from pub.dev at
the versions in `pubspec.lock`. Only `lib/features/github/data/android_secure_store.dart`
imports it, and Plumo uses it on Android only.

| | |
|---|---|
| Upstream | flutter_secure_storage 11.2.0, pub.dev archive SHA-256 `d4e1fb6b2cb524868929e78dc0282fa000554b22060fb53789dc481c9fc95bb8` (the `pubspec.lock` entry before vendoring) |
| Patch | `plumo.patch`, against that archive |
| Removed | `example/`, `test/`, `analysis_options.yaml` (upstream's, for its own lints) |
| Owner's decision | 2026-11-29, M7 (`docs/09-milestones.md`, M7) |

## Why

Upstream writes Android's shared preferences with `SharedPreferences.Editor.apply()`,
which updates memory and returns before the data reaches the disk. A write
was reported as successful, and a process that ended right after it lost it.
Plumo's credential rules (ADR-017, section 6) need a rotated token pair to be
on disk before it is handed out. Plumo's own test, killing the release app
right after a successful save, found no record on the next launch with
upstream, every time.

Upstream also, with `resetOnError` (its default, which Plumo keeps for a lost
Keystore key), turned any failure of a `delete` or `deleteAll` call into
`success("Data has been reset")`, and answered a failed write by deleting
the stored value and retrying.

## What the patch changes

Encryption, Android Keystore use, key wrapping, algorithms, preference names,
and the stored format are unchanged. Existing data reads as before.

1. **Every write is committed synchronously and checked.** `DurableCommit.require`
   calls `commit()` and throws `DurableWriteFailedException` when Android does
   not confirm that the change reached the disk. It replaces every `apply()`:
   - stored values (`writeUnsafe`), `delete`, and `deleteAll`;
   - the wrapped storage key (`StorageCipherImplementationGCM`), the encrypted
     app key (`StorageCipherImplementationAES23`), and the key cipher's IV
     (`KeyCipherImplementationAES23`), without which stored values cannot be
     decrypted;
   - the algorithm markers (`StorageCipherFactory`, and the reset path), key
     deletions, the reset of values and wrapped keys, the namespace key
     recoveries, and the upgrade inspector's status marker.

   Two `commit()` calls whose result upstream ignored (the migration marker and
   `updateAlgorithmMarkers`) are checked too.
2. **An unconfirmed commit is reported as the error it is,** with the stable
   marker `PLUMO_PERSISTENCE_UNCONFIRMED` at the start of its message:
   - `write` does not delete the stored value and retry on it;
   - the plugin's `resetOnError` handler never turns it into success or a
     reset;
   - an unconfirmed deletion made while handling another error (`resetOnError`
     deleting a value that cannot be decrypted) is reported as unconfirmed,
     not hidden behind the error that caused it, and the reset after a key
     mismatch stops at an unconfirmed key deletion instead of logging it as
     "may not exist".

   Dart receives a `PlatformException` whose message, or whose details (the
   stack trace with its causes), carry the marker.
3. `pubspec.yaml`: `resolution: workspace` (upstream's monorepo) replaced by
   `publish_to: none`, and its dev dependencies removed.

**`commit() == false` means persistence is unconfirmed, not that nothing was
written.** Android has already changed the process's in-memory preferences,
and the file may or may not hold the change. So Plumo's adapter
(`lib/features/github/data/android_secure_store.dart`) treats it as
`SecureStoreUnconfirmed`: from then on, for the rest of the process, every
read, write, and deletion through any instance fails, the credential provider
hands out no token (including one it read before), and nothing is deleted,
since the new value may be on disk. A restart reloads the preferences from
disk, and the disk decides: a new pair that landed is used as it is; an old
pair with its refresh marker is an interrupted rotation, tried once (ADR-017,
section 6).

**The backup migration is permanently excluded.** `MigrationBackup` and its
steps in `FlutterSecureStorage` run only with `migrateWithBackup`, during a
change of cipher algorithm. Plumo pins `migrateWithBackup: false` and the
default algorithms, and only `AndroidSecureStore` constructs the plugin; a test
(`test/features/github/data/android_secure_store_options_test.dart`) keeps
both true. Several of that path's commits are unchecked (its backup clean-ups
and the key restore and revert in `FlutterSecureStorage`), and it is left
exactly as upstream wrote it. Before Plumo ever enables it, or changes its
algorithms, the patch must first extend to it.

**Threads.** Every method call runs on the plugin's own worker `HandlerThread`
(`FlutterSecureStoragePlugin.onMethodCall`), never on the UI thread, so the
blocking `commit()` does not block the UI. Results are posted back to the
main thread as before.

**What this guarantees, and what not.** The tests below kill the process at
every step: that is resilience against process crashes and termination. It is
not a guarantee against sudden power loss: `commit()` waits for Android's
write of the preferences file, and what survives a power cut depends on the
file system and the device.

## Validation

All on the Android ARM64 release build under the emulator's translation
unless said otherwise.

- `integration_test_network/credential_durability_harness.dart`, a release
  build that kills its own process (SIGKILL) right after each successful step:
  save, rotation, a refresh marker, recovery with the stored token, recovery
  ending in Reconnect required, and the deletion. Run with
  `dart run tools/run_credential_durability.dart android`. With this patch it
  passes from cleared app data, repeatedly; with upstream 11.2.0 it fails at
  the first step ("no record after the kill").
- `integration_test/secure_store_commit_failure_test.dart` (debug) makes the
  app's `shared_prefs` folder read-only, so `commit()` really returns false: a
  save fails as unconfirmed, and afterwards, with the folder writable again,
  every read, write, and deletion of that process still fails. With upstream
  the failed save was reported as success.
- `integration_test/secure_store_unconfirmed_rotation_test.dart` (debug): a
  refresh whose new pair cannot be committed leaves no token usable in the
  same process, through the same provider or a new one, and sends no second
  refresh.
- `integration_test_network/credential_unconfirmed_harness.dart`: the same
  unconfirmed rotation, then a real restart: the store is usable again, the
  disk holds the old pair and its marker, the stored refresh token is tried
  once, and the refusal is Reconnect required with the record and marker
  deleted.
- `integration_test_network/credential_corruption_harness.dart`: genuine
  corruption between restarts, with `resetOnError`. A stored value whose
  ciphertext is corrupted is reset to no record, without a crash, and the
  reset is on disk after the next restart; a corrupted wrapped app key resets
  the store's data and keys, and storing works again with a new key.
- `integration_test_network/credential_restart_harness.dart`: a credential
  survives a restart and an app update, with no delay before the process
  ends.

## Tracking upstream

The version stays pinned. To move to a new upstream release:

1. Read its changelog, license, and Android sources for changes to writes,
   `resetOnError`, and threading. If upstream now commits synchronously and
   reports failures, drop this copy and depend on pub.dev again.
2. Otherwise unpack the new archive into a scratch folder, apply the patch,
   and resolve what no longer applies:

   ```
   git apply --ignore-whitespace -p1 path/to/plumo.patch
   ```

   Check that no `.apply()` remains under `android/src/main/java`, that every
   `commit()` result is checked outside the backup migration, that
   `DurableWriteFailedException` still bypasses the `resetOnError` handlers and
   is never swallowed, and that its message still starts with the marker
   the Dart adapter matches.
3. Replace this folder's contents with the result (keeping this file), remove
   `example/`, `test/`, and `analysis_options.yaml`, regenerate `plumo.patch`
   against the new archive, and update the table above.
4. Run every validation above, and the app's Android tests.

The repository's pre-commit hooks normalize this folder like every other one
(CRLF line endings, no trailing spaces, a final newline), so it differs from
upstream in whitespace. Compare ignoring it (`diff -r -w -B`, which shows only
the patch), and apply the patch with `--ignore-whitespace`.
