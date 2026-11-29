// An unconfirmed rotation, then a real restart (M7, owner, 2026-11-29), on
// an Android release build through the patched flutter_secure_storage.
//
// Launch 1: store a pair that must be refreshed; during the refresh, after
// GitHub "answered", make the app's shared preferences folder read-only, so
// that the commit of the new pair really returns false. In this process the
// store then refuses everything and no provider uses a token; the folder is
// made writable again and the process killed (SIGKILL).
// Launch 2, a fresh process: the store is usable again, the disk holds the
// old pair and the refresh marker, the old refresh token is tried once,
// GitHub's refusal (it rotated) is Reconnect required, and the record and
// marker are deleted.
//
// Lines are PLUMO-DURABLE <...>, so tools/run_credential_durability.dart
// runs it:
//   PLUMO_ABI=arm64-v8a flutter build apk --release --target-platform android-arm64 \
//     -t integration_test_network/credential_unconfirmed_harness.dart
//   adb install -r build/app/outputs/flutter-apk/app-release.apk
//   dart run tools/run_credential_durability.dart android
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/android_secure_store.dart';
import 'package:plumo/features/github/data/github_credential_provider.dart';
import 'package:plumo/features/github/data/github_oauth.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

const int _user = 999000005;

void _log(String line) {
  // ignore: avoid_print
  print('PLUMO-DURABLE $line');
}

Never _kill() {
  Process.killPid(pid, ProcessSignal.sigkill);
  exit(99);
}

void _check(bool ok, String what) {
  if (!ok) {
    throw StateError(what);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final Directory support = await getApplicationSupportDirectory();
  final Directory prefs = Directory(
    p.join(support.parent.path, 'shared_prefs'),
  );
  final File state = File(p.join(support.path, 'unconfirmed_step.txt'));
  Future<void> chmod(String mode) async {
    final ProcessResult r = await Process.run('chmod', <String>[
      mode,
      prefs.path,
    ]);
    _check(r.exitCode == 0, 'chmod $mode: ${r.stderr}');
  }

  final FileAccountLock lock = FileAccountLock(
    folder: Directory(p.join(support.path, 'locks')),
  );
  final int step = state.existsSync()
      ? int.parse(state.readAsStringSync().trim())
      : 1;
  try {
    if (step == 1) {
      final GitHubCredentials credentials = GitHubCredentials(
        AndroidSecureStore(),
      );
      await credentials.forget(_user);
      final DateTime now = DateTime.now().toUtc();
      await credentials.save(
        GitHubCredentialRecord(
          userId: _user,
          generation: 1,
          tokens: GitHubTokenPair(
            accessToken: 'ghu_unconfirmed_old',
            accessExpiresAt: now.subtract(const Duration(minutes: 1)),
            refreshToken: 'ghr_unconfirmed_old',
            refreshExpiresAt: now.add(const Duration(days: 180)),
          ),
        ),
      );
      state.writeAsStringSync('2', flush: true);
      int refreshes = 0;
      GitHubCredentialProvider provider() => GitHubCredentialProvider(
        userId: _user,
        credentials: GitHubCredentials(AndroidSecureStore()),
        lock: lock,
        refresh: (String old) async {
          refreshes++;
          await chmod('551');
          return GitHubTokenPair(
            accessToken: 'ghu_unconfirmed_new',
            accessExpiresAt: now.add(const Duration(hours: 8)),
            refreshToken: 'ghr_unconfirmed_new',
            refreshExpiresAt: now.add(const Duration(days: 180)),
          );
        },
      );
      final GitHubCredentialProvider first = provider();
      final CredentialPreparation failed = await first.prepare();
      await chmod('771');
      _check(
        failed is CredentialUnavailable && failed.unconfirmed,
        'the unconfirmed save was not reported: $failed',
      );
      for (final CredentialPreparation again in <CredentialPreparation>[
        await first.prepare(),
        await first.prepare(force: true),
        await provider().prepare(),
      ]) {
        _check(
          again is CredentialUnavailable && again.unconfirmed,
          'a token was usable after the unconfirmed save: $again',
        );
      }
      _check(refreshes == 1, 'a second refresh was sent');
      _check(
        first.credentialsFor('https://github.com/o/r.git') == null,
        'the provider handed out a token',
      );
      _log(
        'step 1 unconfirmed rotation: nothing usable in this process; '
        'killing',
      );
      _kill();
    }
    if (step == 2) {
      _check(!AndroidSecureStore.stopped, 'the restart did not reset');
      final GitHubCredentials credentials = GitHubCredentials(
        AndroidSecureStore(),
      );
      final CredentialRead read = await credentials.load(_user);
      _check(read is CredentialFound, 'no record after the restart: $read');
      final GitHubCredentialRecord r = (read as CredentialFound).record;
      _check(
        r.generation == 1 && r.tokens.refreshToken == 'ghr_unconfirmed_old',
        'the disk does not hold the old pair: $r',
      );
      _check(
        (await credentials.marker(_user))?.generation == 1,
        'the refresh marker is gone',
      );
      final List<String> tried = <String>[];
      final CredentialPreparation after = await GitHubCredentialProvider(
        userId: _user,
        credentials: credentials,
        lock: lock,
        refresh: (String old) async {
          tried.add(old);
          throw const RefreshRejected('rotated');
        },
      ).prepare();
      _check(
        after is CredentialReconnectRequired &&
            after.reason == ReconnectReason.lostDuringRefresh,
        'expected Reconnect required: $after',
      );
      _check(
        tried.length == 1 && tried.single == 'ghr_unconfirmed_old',
        'the stored token was not tried exactly once: $tried',
      );
      _check(
        await credentials.load(_user) is CredentialMissing &&
            await credentials.marker(_user) == null,
        'the record or marker was not deleted',
      );
      state.deleteSync();
      _log('step 2 the restart read the disk: Reconnect required');
      _log('DONE PASS');
      exit(0);
    }
    throw StateError('unknown step $step');
  } on Object catch (error) {
    try {
      await chmod('771');
    } on Object {
      // Best effort.
    }
    if (state.existsSync()) {
      state.deleteSync();
    }
    _log('FAIL at step $step: $error');
    exit(1);
  }
}
