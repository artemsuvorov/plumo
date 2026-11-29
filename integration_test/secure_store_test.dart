import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:plumo/features/github/data/android_secure_store.dart';
import 'package:plumo/features/github/data/windows_credential_manager.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

/// The platform's secure store as the app uses it (M7, slice 4): the
/// Android Keystore-backed store on Android, Credential Manager on Windows.
/// A record of a whole token pair round-trips as one entry.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final SecureStore store = Platform.isAndroid
      ? AndroidSecureStore()
      : WindowsCredentialManager();
  final int user = 900000000 + Random.secure().nextInt(1 << 24);
  final GitHubCredentials credentials = GitHubCredentials(store);

  tearDown(() => credentials.forget(user));

  testWidgets('a record and its marker round-trip, and forget removes them', (
    _,
  ) async {
    expect(await credentials.load(user), isA<CredentialMissing>());
    final GitHubCredentialRecord r = GitHubCredentialRecord(
      userId: user,
      generation: 3,
      tokens: GitHubTokenPair(
        accessToken: 'ghu_device_test_access',
        accessExpiresAt: DateTime.utc(2026, 12, 1),
        refreshToken: 'ghr_device_test_refresh',
        refreshExpiresAt: DateTime.utc(2027, 6, 1),
      ),
    );
    await credentials.save(r);
    await credentials.setMarker(
      user,
      RefreshMarker(generation: 3, startedAt: DateTime.utc(2026, 11, 29)),
    );
    final GitHubCredentialRecord back =
        ((await credentials.load(user)) as CredentialFound).record;
    expect(back.generation, 3);
    expect(back.tokens.refreshToken, 'ghr_device_test_refresh');
    expect((await credentials.marker(user))!.generation, 3);

    await credentials.forget(user);
    expect(await credentials.load(user), isA<CredentialMissing>());
    expect(await credentials.marker(user), isNull);
  });
}
