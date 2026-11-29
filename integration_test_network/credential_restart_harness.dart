// Credentials survive a restart and an app update (M7, slice 10; ADR-017,
// section 9), on a release build, through the store the app uses:
// Credential Manager on Windows, the Keystore-backed store on Android.
//
// Launch it twice. The first launch finds no record of the test account
// and writes one; the second finds it, checks every field, and deletes it.
// On Android, reinstalling the APK between the launches (adb install -r)
// is an app update. Each launch prints one PLUMO_CREDENTIAL line, and on
// Windows writes it to the file named by the first argument.
//
//   flutter build windows --release -t integration_test_network/credential_restart_harness.dart
//   build\windows\x64\runner\Release\plumo.exe <out.txt>   (twice)
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:plumo/features/github/data/android_secure_store.dart';
import 'package:plumo/features/github/data/windows_credential_manager.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

/// A test-only account ID that no GitHub account of the tests uses.
const int _user = 999000001;

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final GitHubCredentials credentials = GitHubCredentials(
    Platform.isWindows ? WindowsCredentialManager() : AndroidSecureStore(),
  );
  final GitHubCredentialRecord expected = GitHubCredentialRecord(
    userId: _user,
    generation: 7,
    tokens: GitHubTokenPair(
      accessToken: 'ghu_restart_harness_access',
      accessExpiresAt: DateTime.utc(2030),
      refreshToken: 'ghr_restart_harness_refresh',
      refreshExpiresAt: DateTime.utc(2031),
    ),
  );
  String line;
  int code = 0;
  try {
    final CredentialRead read = await credentials.load(_user);
    if (read is CredentialMissing && !read.unreadable) {
      await credentials.save(expected);
      line = 'WROTE';
    } else if (read is CredentialFound) {
      final GitHubCredentialRecord r = read.record;
      final bool same =
          r.generation == expected.generation &&
          r.tokens.accessToken == expected.tokens.accessToken &&
          r.tokens.refreshToken == expected.tokens.refreshToken &&
          r.tokens.accessExpiresAt == expected.tokens.accessExpiresAt &&
          r.tokens.refreshExpiresAt == expected.tokens.refreshExpiresAt;
      await credentials.forget(_user);
      line = same ? 'READ PASS' : 'READ FAIL: the record changed';
      code = same ? 0 : 1;
    } else {
      line = 'FAIL: $read';
      code = 1;
    }
  } on Object catch (error) {
    line = 'FAIL: $error';
    code = 1;
  }
  if (args.contains('--settle') || Platform.isAndroid) {
    // flutter_secure_storage writes Android's shared preferences with
    // apply(), which reaches the disk asynchronously: an exit right after
    // a write can lose it (found in slice 10). The settle time lets it
    // land, so that this harness measures restart and update, not that.
    await Future<void>.delayed(const Duration(seconds: 2));
  }
  // ignore: avoid_print
  print('PLUMO_CREDENTIAL $line');
  if (args.isNotEmpty) {
    File(args.first).writeAsStringSync(line);
  }
  exit(code);
}
