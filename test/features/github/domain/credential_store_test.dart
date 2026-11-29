import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/github/data/windows_credential_manager.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';

/// The credential record and its store (M7, slice 4; ADR-017, section 6).
void main() {
  GitHubCredentialRecord record({int gen = 1, int user = 583231}) =>
      GitHubCredentialRecord(
        userId: user,
        generation: gen,
        tokens: GitHubTokenPair(
          accessToken: 'ghu_access$gen',
          accessExpiresAt: DateTime.utc(2026, 11, 29, 20),
          refreshToken: 'ghr_refresh$gen',
          refreshExpiresAt: DateTime.utc(2027, 5, 30),
        ),
      );

  test('a record round-trips, and its toString holds no token', () {
    final GitHubCredentialRecord r = record(gen: 7);
    final GitHubCredentialRecord back = GitHubCredentialRecord.decode(
      r.encode(),
      userId: 583231,
    )!;
    expect(back.generation, 7);
    expect(back.tokens.accessToken, 'ghu_access7');
    expect(back.tokens.refreshToken, 'ghr_refresh7');
    expect(back.tokens.accessExpiresAt, r.tokens.accessExpiresAt);
    expect(back.tokens.refreshExpiresAt, r.tokens.refreshExpiresAt);
    expect('$back', isNot(contains('gh')));
  });

  test('a record of another account, or of another shape, is no record', () {
    expect(GitHubCredentialRecord.decode(record().encode(), userId: 1), isNull);
    for (final String bad in <String>[
      '',
      'not json',
      '[]',
      '{"v":2,"user":583231}',
      '{"v":1,"user":583231,"gen":1,"at":"","atx":1,"rt":"r","rtx":1}',
    ]) {
      expect(GitHubCredentialRecord.decode(bad, userId: 583231), isNull);
    }
  });

  test('the whole pair fits one Windows credential, even with long tokens', () {
    final GitHubCredentialRecord long = GitHubCredentialRecord(
      userId: 9007199254740991,
      generation: 1 << 40,
      tokens: GitHubTokenPair(
        accessToken: 'ghu_${'a' * 255}',
        accessExpiresAt: DateTime.utc(2099),
        refreshToken: 'ghr_${'r' * 255}',
        refreshExpiresAt: DateTime.utc(2099),
      ),
    );
    expect(utf8.encode(long.encode()).length, lessThan(maxCredentialBlobBytes));
  });

  group('GitHubCredentials', () {
    late MemorySecureStore store;
    late GitHubCredentials credentials;

    setUp(() {
      store = MemorySecureStore();
      credentials = GitHubCredentials(store);
    });

    test('one entry per account, named by the numeric user ID', () async {
      await credentials.save(record());
      expect(store.entries.keys, <String>['Plumo/github/583231']);
      expect(
        ((await credentials.load(583231)) as CredentialFound).record.generation,
        1,
      );
    });

    test('nothing, an unreadable entry, and an unusable store', () async {
      expect(await credentials.load(583231), isA<CredentialMissing>());
      store.entries['Plumo/github/583231'] = 'garbage';
      expect(
        ((await credentials.load(583231)) as CredentialMissing).unreadable,
        isTrue,
      );
      store.failure = const SecureStoreFailure('locked');
      expect(await credentials.load(583231), isA<CredentialStoreUnavailable>());
    });

    test('the marker holds no secret, and forget removes both', () async {
      await credentials.save(record());
      await credentials.setMarker(
        583231,
        RefreshMarker(generation: 1, startedAt: DateTime.utc(2026, 11, 29)),
      );
      final String marker = store.entries['Plumo/github/583231/refreshing']!;
      expect(marker, isNot(contains('gh')));
      expect((await credentials.marker(583231))!.generation, 1);
      await credentials.forget(583231);
      expect(store.entries, isEmpty);
    });
  });
}
