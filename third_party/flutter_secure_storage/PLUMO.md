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
   calls `commit()` and throws `DurableWriteFailedException` when Android
   reports that the change did not reach the disk. It replaces every `apply()`:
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
2. **A failed commit is reported as the error it is.** `write` does not delete
   the stored value and retry on it, and the plugin's `resetOnError` handler
   never turns it into success or a reset. Dart receives a `PlatformException`,
   which Plumo reports as `SecureStoreFailure`.
3. `pubspec.yaml`: `resolution: workspace` (upstream's monorepo) replaced by
   `publish_to: none`, and its dev dependencies removed.

**Not changed, on purpose:** the backup migration (`MigrationBackup`, and its
steps in `FlutterSecureStorage`), which runs only with `migrateWithBackup`,
off by default and never set by Plumo. Its commits were already synchronous.

**Threads.** Every method call runs on the plugin's own worker `HandlerThread`
(`FlutterSecureStoragePlugin.onMethodCall`), never on the UI thread, so the
blocking `commit()` does not block the UI. Results are posted back to the
main thread as before.

**A known limit of Android's API:** after a failed `commit()`, the process's
in-memory preferences may already hold the unwritten value until it restarts.
Plumo treats the failure as a failure (a lost rotated pair is Reconnect
required, ADR-017, section 6), so it never relies on that value.

## Validation

- `integration_test_network/credential_durability_harness.dart`, a release
  build that kills its own process (SIGKILL) right after each successful step:
  save, rotation, a refresh marker, recovery with the stored token, recovery
  ending in Reconnect required, and the deletion. Run with
  `dart run tools/run_credential_durability.dart android`. With this patch it
  passes from cleared app data, repeatedly; with upstream 11.2.0 it fails at
  the first step ("no record after the kill").
- `integration_test/secure_store_commit_failure_test.dart` makes the app's
  `shared_prefs` folder read-only, so `commit()` really fails: a save and a
  delete must fail. It passes with this patch and fails with upstream, which
  reports the failed save as success.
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
   `commit()` result is checked, and that `DurableWriteFailedException` still
   bypasses the `resetOnError` handlers.
3. Replace this folder's contents with the result (keeping this file), remove
   `example/`, `test/`, and `analysis_options.yaml`, regenerate `plumo.patch`
   against the new archive, and update the table above.
4. Run the three validations above on an Android release build, and the
   app's Android tests.

The repository's pre-commit hooks normalize this folder like every other one
(CRLF line endings, no trailing spaces, a final newline), so it differs from
upstream in whitespace. Compare ignoring it (`diff -r -w -B`, which shows only
the patch), and apply the patch with `--ignore-whitespace`.
