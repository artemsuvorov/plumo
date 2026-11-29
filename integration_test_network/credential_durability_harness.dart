// Credential durability under real process termination (M7, owner,
// 2026-11-29), on a release build, through the store the app uses: the
// patched flutter_secure_storage on Android, Credential Manager on Windows.
//
// Each launch first checks what the previous launch stored, then performs
// the next step and kills its own process (SIGKILL; TerminateProcess on
// Windows) at once, right after the store reported success: no delay, no
// flush, no exit handler. Steps:
//   1. save a record;                         killed
//   2. it survived; rotate it (a refresh);    killed
//   3. the rotated pair survived, no marker; leave a refresh marker as an
//      interrupted rotation does;             killed
//   4. recovery: the stored token works once, a new pair is kept;  killed
//   5. it survived; leave a marker again;     killed
//   6. recovery: the stored token is refused, so Reconnect required, and
//      the record and marker are deleted;     killed
//   7. the deletion survived: nothing left.   DONE
//
// tools/run_credential_durability.dart relaunches it until DONE. Lines are
// PLUMO-DURABLE <...> in the log; on Windows the state file is the first
// argument's folder.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/android_secure_store.dart';
import 'package:plumo/features/github/data/github_credential_provider.dart';
import 'package:plumo/features/github/data/github_oauth.dart';
import 'package:plumo/features/github/data/windows_credential_manager.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

/// A test-only account ID no GitHub account of the tests uses.
const int _user = 999000002;

void _log(String line) {
  // ignore: avoid_print
  print('PLUMO-DURABLE $line');
}

Never _kill() {
  Process.killPid(pid, ProcessSignal.sigkill);
  // Not reached; the operating system ends the process.
  exit(99);
}

GitHubTokenPair _pair(String tag, {required bool expiring}) {
  final DateTime now = DateTime.now().toUtc();
  return GitHubTokenPair(
    accessToken: 'ghu_durable_$tag',
    // An expiring token makes prepare() refresh.
    accessExpiresAt: expiring
        ? now.subtract(const Duration(minutes: 1))
        : now.add(const Duration(hours: 8)),
    refreshToken: 'ghr_durable_$tag',
    refreshExpiresAt: now.add(const Duration(days: 180)),
  );
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final Directory stateDir = args.isNotEmpty
      ? Directory(args.first)
      : await getApplicationSupportDirectory();
  final File state = File(p.join(stateDir.path, 'durability_step.txt'));
  final GitHubCredentials credentials = GitHubCredentials(
    Platform.isWindows ? WindowsCredentialManager() : AndroidSecureStore(),
  );
  GitHubCredentialProvider provider(
    Future<GitHubTokenPair> Function(String) refresh,
  ) => GitHubCredentialProvider(
    userId: _user,
    credentials: credentials,
    refresh: refresh,
    lock: FileAccountLock(folder: Directory(p.join(stateDir.path, 'locks'))),
  );

  final int step = state.existsSync()
      ? int.parse(state.readAsStringSync().trim())
      : 1;
  try {
    // The step number is written before the step, never after it, so the
    // kill follows the store's success directly.
    void next(int n) => state.writeAsStringSync('$n', flush: true);

    switch (step) {
      case 1:
        await credentials.forget(_user);
        next(2);
        await credentials.save(
          GitHubCredentialRecord(
            userId: _user,
            tokens: _pair('one', expiring: true),
            generation: 1,
          ),
        );
        _log('step 1 saved; killing');
        _kill();
      case 2:
        final GitHubCredentialRecord r = await _expect(credentials, 1, 'one');
        _log('step 2 found generation ${r.generation} after the kill');
        next(3);
        final CredentialPreparation rotated = await provider((
          String old,
        ) async {
          if (old != 'ghr_durable_one') {
            throw StateError('refreshed with the wrong token');
          }
          return _pair('two', expiring: false);
        }).prepare();
        if (rotated is! CredentialReady) {
          throw StateError('rotation failed: $rotated');
        }
        _log('step 2 rotated; killing');
        _kill();
      case 3:
        await _expect(credentials, 2, 'two');
        if (await credentials.marker(_user) != null) {
          throw StateError('a refresh marker outlived its refresh');
        }
        _log('step 3 found the rotated pair and no marker');
        next(4);
        await credentials.setMarker(
          _user,
          RefreshMarker(generation: 2, startedAt: DateTime.now().toUtc()),
        );
        _log('step 3 left a marker; killing');
        _kill();
      case 4:
        if ((await credentials.marker(_user))?.generation != 2) {
          throw StateError('the marker did not survive the kill');
        }
        next(5);
        final CredentialPreparation recovered = await provider(
          (String old) async => _pair('three', expiring: false),
        ).prepare();
        if (recovered is! CredentialReady) {
          throw StateError('recovery failed: $recovered');
        }
        _log('step 4 recovered with the stored token; killing');
        _kill();
      case 5:
        await _expect(credentials, 3, 'three');
        if (await credentials.marker(_user) != null) {
          throw StateError('the marker outlived the recovery');
        }
        next(6);
        await credentials.setMarker(
          _user,
          RefreshMarker(generation: 3, startedAt: DateTime.now().toUtc()),
        );
        _log('step 5 left a marker again; killing');
        _kill();
      case 6:
        next(7);
        final CredentialPreparation lost = await provider(
          (String old) async => throw const RefreshRejected('rotated'),
        ).prepare();
        if (lost is! CredentialReconnectRequired ||
            lost.reason != ReconnectReason.lostDuringRefresh) {
          throw StateError('expected Reconnect required, got $lost');
        }
        _log('step 6 Reconnect required, record deleted; killing');
        _kill();
      case 7:
        final CredentialRead read = await credentials.load(_user);
        if (read is! CredentialMissing || read.unreadable) {
          throw StateError('the deletion did not survive the kill: $read');
        }
        if (await credentials.marker(_user) != null) {
          throw StateError('the marker deletion did not survive the kill');
        }
        state.deleteSync();
        _log('DONE PASS');
        exit(0);
      default:
        throw StateError('unknown step $step');
    }
  } on Object catch (error) {
    _log('FAIL at step $step: $error');
    if (state.existsSync()) {
      state.deleteSync();
    }
    await credentials.forget(_user);
    exit(1);
  }
}

Future<GitHubCredentialRecord> _expect(
  GitHubCredentials credentials,
  int generation,
  String tag,
) async {
  final CredentialRead read = await credentials.load(_user);
  if (read is! CredentialFound) {
    throw StateError(
      'no record after the kill (expected generation '
      '$generation): $read',
    );
  }
  final GitHubCredentialRecord r = read.record;
  if (r.generation != generation ||
      r.tokens.accessToken != 'ghu_durable_$tag' ||
      r.tokens.refreshToken != 'ghr_durable_$tag') {
    throw StateError('expected generation $generation ($tag), found $r');
  }
  return r;
}
