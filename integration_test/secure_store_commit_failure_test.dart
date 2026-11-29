import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/github/data/android_secure_store.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

/// A failed commit is never reported as success (M7, owner, 2026-11-29;
/// third_party/flutter_secure_storage/PLUMO.md). The app's shared
/// preferences folder is made read-only, so Android's commit() really
/// fails; writing and deleting must then fail with SecureStoreFailure, and
/// resetOnError must not turn either into "success".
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
  });

  tearDown(() async {
    if (!Platform.isAndroid) {
      return;
    }
    await chmod('771');
    await credentials.forget(user);
  });

  testWidgets('a write and a delete whose commit fails are errors', (_) async {
    if (!Platform.isAndroid) {
      return; // Android's shared preferences only.
    }
    await credentials.save(record(1));
    expect(prefs.existsSync(), isTrue);

    await chmod('551');
    await expectLater(
      credentials.save(record(2)),
      throwsA(
        isA<SecureStoreFailure>().having(
          (SecureStoreFailure f) => f.message,
          'message',
          isNot(contains('ghr_')),
        ),
      ),
    );
    await expectLater(
      credentials.store.delete(GitHubCredentials.recordName(user)),
      throwsA(isA<SecureStoreFailure>()),
    );
  });
}
