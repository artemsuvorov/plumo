import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/android_secure_store.dart';
import 'package:plumo/features/github/data/github_credential_provider.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

/// A token rotation whose save is unconfirmed (owner, 2026-11-29), on the
/// real patched store: the shared preferences folder becomes read-only
/// after GitHub "answered" the refresh and before the new pair is stored.
/// In the same process no token is then used, by any provider, and no
/// second refresh is sent. Android only.
///
/// What a restart then finds on disk is checked by
/// integration_test_network/credential_unconfirmed_harness.dart, whose
/// launches are real process restarts.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const int user = 999000004;
  late Directory prefs;
  late Directory support;
  final GitHubCredentials credentials = GitHubCredentials(AndroidSecureStore());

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
    support = await getApplicationSupportDirectory();
    prefs = Directory(p.join(support.parent.path, 'shared_prefs'));
    await credentials.forget(user);
  });

  tearDown(() async {
    if (Platform.isAndroid) {
      await chmod('771');
    }
  });

  testWidgets('a failed rotation leaves no token usable in this process', (
    _,
  ) async {
    if (!Platform.isAndroid) {
      return;
    }
    final DateTime now = DateTime.now().toUtc();
    await credentials.save(
      GitHubCredentialRecord(
        userId: user,
        generation: 1,
        tokens: GitHubTokenPair(
          accessToken: 'ghu_rotation_old',
          accessExpiresAt: now.subtract(const Duration(minutes: 1)),
          refreshToken: 'ghr_rotation_old',
          refreshExpiresAt: now.add(const Duration(days: 180)),
        ),
      ),
    );
    int refreshes = 0;
    GitHubCredentialProvider provider() => GitHubCredentialProvider(
      userId: user,
      credentials: GitHubCredentials(AndroidSecureStore()),
      lock: FileAccountLock(folder: Directory(p.join(support.path, 'locks'))),
      refresh: (String old) async {
        refreshes++;
        // GitHub has rotated; the disk now refuses the new pair.
        await chmod('551');
        return GitHubTokenPair(
          accessToken: 'ghu_rotation_new',
          accessExpiresAt: now.add(const Duration(hours: 8)),
          refreshToken: 'ghr_rotation_new',
          refreshExpiresAt: now.add(const Duration(days: 180)),
        );
      },
    );

    final GitHubCredentialProvider first = provider();
    final CredentialUnavailable failed =
        await first.prepare() as CredentialUnavailable;
    expect(failed.unconfirmed, isTrue);
    expect(refreshes, 1);
    expect(first.credentialsFor('https://github.com/o/r.git'), isNull);
    await chmod('771');

    // Another read or refresh in this process, through the same provider
    // and a new one: nothing is used, and no second refresh is sent.
    for (final CredentialPreparation again in <CredentialPreparation>[
      await first.prepare(),
      await first.prepare(force: true),
      await provider().prepare(),
    ]) {
      expect(again, isA<CredentialUnavailable>());
      expect((again as CredentialUnavailable).unconfirmed, isTrue);
    }
    expect(refreshes, 1);
    expect(first.credentialsFor('https://github.com/o/r.git'), isNull);
    await expectLater(
      GitHubCredentials(AndroidSecureStore()).store
          .read(GitHubCredentials.recordName(user)),
      throwsA(isA<SecureStoreUnconfirmed>()),
    );
  });
}
