import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/github/data/android_secure_store.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

/// An unconfirmed commit is never reported as success, and stops the store
/// for the rest of the process (M7, owner, 2026-11-29;
/// third_party/flutter_secure_storage/PLUMO.md). The app's shared
/// preferences folder is made read-only, so that Android's commit() really
/// returns false. Android only; one process per file, because the stopped
/// state lasts for the process.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory prefs;
  final GitHubCredentials credentials = GitHubCredentials(AndroidSecureStore());
  const int user = 999000003;

  GitHubCredentialRecord record(int gen) => GitHubCredentialRecord(
    userId: user,
    generation: gen,
    tokens: GitHubTokenPair(
      accessToken: 'ghu_commit_failure_$gen',
      accessExpiresAt: DateTime.utc(2030),
      refreshToken: 'ghr_commit_failure_$gen',
      refreshExpiresAt: DateTime.utc(2031),
    ),
  );

  Future<void> chmod(String mode) async {
    final ProcessResult r = await Process.run('chmod', <String>[
      mode,
      prefs.path,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  }

  setUpAll(() async {
    if (!Platform.isAndroid) {
      return;
    }
    final Directory support = await getApplicationSupportDirectory();
    prefs = Directory(p.join(support.parent.path, 'shared_prefs'));
    // A fresh process: the store is usable, and an earlier run's record of
    // this test account is removed.
    await credentials.forget(user);
  });

  tearDown(() async {
    if (Platform.isAndroid) {
      await chmod('771');
    }
  });

  testWidgets('a write whose commit is unconfirmed is an error, and then '
      'every call fails until restart', (_) async {
    if (!Platform.isAndroid) {
      return; // Android's shared preferences only.
    }
    await credentials.save(record(1));
    expect(prefs.existsSync(), isTrue);

    await chmod('551');
    await expectLater(
      credentials.save(record(2)),
      throwsA(
        isA<SecureStoreUnconfirmed>().having(
          (SecureStoreFailure f) => f.message,
          'message',
          isNot(contains('ghr_')),
        ),
      ),
    );
    expect(AndroidSecureStore.stopped, isTrue);
    await chmod('771');

    // The folder is writable again, and still nothing is read or written:
    // memory may hold the unconfirmed record 2.
    final GitHubCredentials fresh = GitHubCredentials(AndroidSecureStore());
    expect(await fresh.load(user), isA<CredentialStoreUnavailable>());
    expect(
      ((await fresh.load(user)) as CredentialStoreUnavailable).unconfirmed,
      isTrue,
    );
    await expectLater(
      fresh.store.delete(GitHubCredentials.recordName(user)),
      throwsA(isA<SecureStoreUnconfirmed>()),
    );
    await expectLater(
      fresh.save(record(3)),
      throwsA(isA<SecureStoreUnconfirmed>()),
    );
  });
}
