// Genuine corruption, recovered by resetOnError through the patched
// flutter_secure_storage (M7, owner, 2026-11-29), on an Android release
// build. Each launch is a fresh process, and the preference files are
// changed before the plugin first loads them.
//
//   1. store a record;                                         killed
//   2. corrupt its ciphertext in shared_prefs/plumo_credentials.xml; reading
//      cannot decrypt it, resetOnError deletes it (a checked commit), and
//      the read finds no record: Reconnect required, no crash;  killed
//   3. the deletion is on disk; store a new record;            killed
//   4. corrupt the wrapped app key in
//      shared_prefs/FlutterSecureKeyStorage:plumo_credentials.xml; the store
//      cannot unwrap it, resets its data and keys, and finds no record;
//      storing works again with a new key;                     killed
//   5. that record reads back; it is removed.                  DONE
//
// Lines are PLUMO-DURABLE <...>; run with
//   dart run tools/run_credential_durability.dart android
import 'dart:io';
import 'dart:math';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/github/data/android_secure_store.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

const int _user = 999000006;

/// The patched plugin's wrapped-key preference
/// (`StorageCipherImplementationGCM.WRAPPED_KEY_PREF`).
const String _wrappedKeyPref =
    'AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK';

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

GitHubCredentialRecord _record(String tag) => GitHubCredentialRecord(
  userId: _user,
  generation: 1,
  tokens: GitHubTokenPair(
    accessToken: 'ghu_corruption_$tag',
    accessExpiresAt: DateTime.utc(2030),
    refreshToken: 'ghr_corruption_$tag',
    refreshExpiresAt: DateTime.utc(2031),
  ),
);

/// Replaces the value of the `<string>` whose name ends with [nameSuffix]
/// in [file] with random base64 of [bytes] bytes. True when one was found.
bool _corrupt(File file, String nameSuffix, int bytes) {
  final String xml = file.readAsStringSync();
  final RegExp entry = RegExp(
    '(<string name="[^"]*${RegExp.escape(nameSuffix)}">)([^<]*)(</string>)',
  );
  final Random r = Random.secure();
  final String garbage = base64.encode(<int>[
    for (int i = 0; i < bytes; i++) r.nextInt(256),
  ]);
  bool found = false;
  final String changed = xml.replaceFirstMapped(entry, (Match m) {
    found = true;
    return '${m[1]}$garbage${m[3]}';
  });
  if (found) {
    file.writeAsStringSync(changed, flush: true);
  }
  return found;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final Directory support = await getApplicationSupportDirectory();
  final Directory prefs = Directory(
    p.join(support.parent.path, 'shared_prefs'),
  );
  final File state = File(p.join(support.path, 'corruption_step.txt'));
  final int step = state.existsSync()
      ? int.parse(state.readAsStringSync().trim())
      : 1;
  void next(int n) => state.writeAsStringSync('$n', flush: true);
  // No plugin call happens before the corruption of each step.
  final GitHubCredentials credentials = GitHubCredentials(AndroidSecureStore());
  try {
    switch (step) {
      case 1:
        await credentials.forget(_user);
        next(2);
        await credentials.save(_record('one'));
        _log('step 1 stored; killing');
        _kill();
      case 2:
        _check(
          _corrupt(
            File(p.join(prefs.path, 'plumo_credentials.xml')),
            '_${GitHubCredentials.recordName(_user)}',
            120,
          ),
          'the stored record was not found to corrupt',
        );
        next(3);
        final CredentialRead read = await credentials.load(_user);
        _check(
          read is CredentialMissing,
          'a corrupt value was not reset to no record: $read',
        );
        _check(!AndroidSecureStore.stopped, 'the reset was unconfirmed');
        _log('step 2 corrupt ciphertext reset: no record, no crash; killing');
        _kill();
      case 3:
        _check(
          await credentials.load(_user) is CredentialMissing,
          'the reset did not survive the restart',
        );
        next(4);
        await credentials.save(_record('two'));
        _log('step 3 reset durable; stored again; killing');
        _kill();
      case 4:
        _check(
          _corrupt(
            File(
              p.join(
                prefs.path,
                'FlutterSecureKeyStorage:plumo_credentials.xml',
              ),
            ),
            _wrappedKeyPref,
            256,
          ),
          'the wrapped key was not found to corrupt',
        );
        next(5);
        final CredentialRead read = await credentials.load(_user);
        _check(
          read is CredentialMissing,
          'a corrupt wrapped key was not reset to no record: $read',
        );
        await credentials.save(_record('three'));
        _log(
          'step 4 corrupt wrapped key reset; stored with a new key; '
          'killing',
        );
        _kill();
      case 5:
        final CredentialRead read = await credentials.load(_user);
        _check(
          read is CredentialFound &&
              read.record.tokens.refreshToken == 'ghr_corruption_three',
          'the record stored after the key reset is not readable: $read',
        );
        await credentials.forget(_user);
        state.deleteSync();
        _log('step 5 readable after the key reset');
        _log('DONE PASS');
        exit(0);
      default:
        throw StateError('unknown step $step');
    }
  } on Object catch (error) {
    if (state.existsSync()) {
      state.deleteSync();
    }
    _log('FAIL at step $step: $error');
    exit(1);
  }
}
