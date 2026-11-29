import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/github_credential_provider.dart';
import 'package:plumo/features/github/data/github_oauth.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_failure.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

import '../../../support/lock_child_process.dart' show dartExecutable;
import '../support/fake_github.dart';
import '../support/file_secure_store.dart';

/// Serialized, crash-safe refresh (M7, slice 5; ADR-017, section 6).
void main() {
  const int user = 583231;
  late DateTime clock;
  late MemorySecureStore store;
  late GitHubCredentials credentials;
  late List<String> refreshedWith;
  late FutureOr<GitHubTokenPair> Function(String) onRefresh;

  GitHubTokenPair pair(
    String tag, {
    Duration valid = const Duration(hours: 8),
  }) => GitHubTokenPair(
    accessToken: 'ghu_$tag',
    accessExpiresAt: clock.add(valid),
    refreshToken: 'ghr_$tag',
    refreshExpiresAt: clock.add(const Duration(days: 180)),
  );

  setUp(() {
    clock = DateTime.utc(2026, 11, 29, 12);
    store = MemorySecureStore();
    credentials = GitHubCredentials(store);
    refreshedWith = <String>[];
    onRefresh = (_) => pair('new');
  });

  GitHubCredentialProvider provider() => GitHubCredentialProvider(
    userId: user,
    credentials: credentials,
    lock: _InProcessLock(),
    now: () => clock,
    refresh: (String token) async {
      refreshedWith.add(token);
      await Future<void>.delayed(Duration.zero);
      return onRefresh(token);
    },
  );

  Future<void> stored(GitHubTokenPair tokens, {int gen = 1}) =>
      credentials.save(
        GitHubCredentialRecord(userId: user, tokens: tokens, generation: gen),
      );

  Future<GitHubCredentialRecord> record() async =>
      ((await credentials.load(user)) as CredentialFound).record;

  test('a token valid beyond the margin is used without a refresh', () async {
    await stored(pair('old'));
    final GitHubCredentialProvider c = provider();
    expect(c.credentialsFor('https://github.com/o/r.git'), isNull);
    expect(await c.prepare(), isA<CredentialReady>());
    expect(refreshedWith, isEmpty);
    final Credential cred = c.credentialsFor('https://github.com/o/r.git')!;
    expect(cred.user, 'x-access-token');
    expect(cred.secret, 'ghu_old');
  });

  test(
    'credentials only for HTTPS on GitHub\'s host, and never expired',
    () async {
      await stored(pair('old'));
      final GitHubCredentialProvider c = provider();
      await c.prepare();
      expect(c.credentialsFor('http://github.com/o/r.git'), isNull);
      expect(c.credentialsFor('https://evil.example/o/r.git'), isNull);
      expect(c.credentialsFor('/local/remote.git'), isNull);
      clock = clock.add(const Duration(hours: 9));
      expect(c.credentialsFor('https://github.com/o/r.git'), isNull);
    },
  );

  test('a token expiring within the margin is refreshed, and the rotated '
      'pair is persisted before it is handed out', () async {
    await stored(pair('old', valid: const Duration(minutes: 20)), gen: 4);
    onRefresh = (_) async {
      // While GitHub answers, nothing new is stored yet.
      expect((await record()).tokens.accessToken, 'ghu_old');
      expect((await credentials.marker(user))!.generation, 4);
      return pair('new');
    };
    final GitHubCredentialProvider c = provider();
    final CredentialReady ready = await c.prepare() as CredentialReady;
    expect(ready.accessToken, 'ghu_new');
    expect(refreshedWith, <String>['ghr_old']);
    final GitHubCredentialRecord r = await record();
    expect(r.generation, 5);
    expect(r.tokens.refreshToken, 'ghr_new');
    expect(await credentials.marker(user), isNull);
    expect(c.credentialsFor('https://github.com/o/r.git')!.secret, 'ghu_new');
  });

  test('concurrent callers make one refresh request', () async {
    await stored(pair('old', valid: const Duration(minutes: 1)));
    final GitHubCredentialProvider c = provider();
    final List<CredentialPreparation> all = await Future.wait(
      <Future<CredentialPreparation>>[for (int i = 0; i < 8; i++) c.prepare()],
    );
    expect(refreshedWith, hasLength(1));
    expect(
      all.map((CredentialPreparation r) => (r as CredentialReady).accessToken),
      everyElement('ghu_new'),
    );
  });

  test('force refreshes a token that still looks valid', () async {
    await stored(pair('old'));
    final GitHubCredentialProvider c = provider();
    expect(
      ((await c.prepare(force: true)) as CredentialReady).accessToken,
      'ghu_new',
    );
  });

  test('a refresh another process made is used, not repeated', () async {
    await stored(pair('old', valid: const Duration(minutes: 1)), gen: 1);
    final GitHubCredentialProvider c = GitHubCredentialProvider(
      userId: user,
      credentials: credentials,
      now: () => clock,
      // While this process waits for the lock, another one refreshes.
      lock: _InProcessLock(before: () => stored(pair('theirs'), gen: 2)),
      refresh: (String t) async {
        refreshedWith.add(t);
        return pair('mine');
      },
    );
    expect(((await c.prepare()) as CredentialReady).accessToken, 'ghu_theirs');
    expect(refreshedWith, isEmpty);
  });

  test('no record, and an unreadable one, need the device flow', () async {
    expect(
      ((await provider().prepare()) as CredentialReconnectRequired).reason,
      ReconnectReason.noCredential,
    );
    store.entries[GitHubCredentials.recordName(user)] = '{"broken"';
    expect(
      ((await provider().prepare()) as CredentialReconnectRequired).reason,
      ReconnectReason.unreadable,
    );
  });

  test('a secure store that cannot be used is not a reconnect', () async {
    store.failure = const SecureStoreFailure('locked');
    expect(await provider().prepare(), isA<CredentialUnavailable>());
  });

  test(
    'an expired refresh token needs the device flow, with no request',
    () async {
      await stored(
        GitHubTokenPair(
          accessToken: 'ghu_old',
          accessExpiresAt: clock.subtract(const Duration(hours: 1)),
          refreshToken: 'ghr_old',
          refreshExpiresAt: clock.subtract(const Duration(minutes: 1)),
        ),
      );
      expect(
        ((await provider().prepare()) as CredentialReconnectRequired).reason,
        ReconnectReason.refreshExpired,
      );
      expect(refreshedWith, isEmpty);
      expect(store.entries, isEmpty);
    },
  );

  test('a refused refresh with no refresh in progress means revoked or '
      'used elsewhere', () async {
    await stored(pair('old', valid: Duration.zero));
    onRefresh = (_) => throw const RefreshRejected('bad_refresh_token');
    expect(
      ((await provider().prepare()) as CredentialReconnectRequired).reason,
      ReconnectReason.revokedOrUsedElsewhere,
    );
    expect(store.entries, isEmpty);
  });

  test('an unknown outcome keeps the marker; the next attempt tries the '
      'stored token once and succeeds when GitHub never rotated', () async {
    await stored(pair('old', valid: Duration.zero), gen: 3);
    onRefresh = (_) =>
        throw const GitHubFailure(GitHubFailureKind.connection, 'no answer');
    expect(await provider().prepare(), isA<CredentialUnavailable>());
    expect((await credentials.marker(user))!.generation, 3);
    expect((await record()).tokens.refreshToken, 'ghr_old');

    onRefresh = (_) => pair('new');
    expect(
      ((await provider().prepare()) as CredentialReady).accessToken,
      'ghu_new',
    );
    expect(refreshedWith, <String>['ghr_old', 'ghr_old']);
    expect((await record()).generation, 4);
    expect(await credentials.marker(user), isNull);
  });

  test(
    'an interrupted rotation whose pair was lost is Reconnect required',
    () async {
      // A previous process sent the refresh and died before storing the new
      // pair: the marker names the stored generation. GitHub already rotated,
      // so the stored refresh token is refused.
      await stored(pair('old'), gen: 3);
      await credentials.setMarker(
        user,
        RefreshMarker(generation: 3, startedAt: clock),
      );
      onRefresh = (_) => throw const RefreshRejected('bad_refresh_token');
      expect(
        ((await provider().prepare()) as CredentialReconnectRequired).reason,
        ReconnectReason.lostDuringRefresh,
      );
      // Even though the stored access token looked valid, it was not used.
      expect(refreshedWith, <String>['ghr_old']);
      expect(store.entries, isEmpty);
    },
  );

  test('a rotated pair that cannot be stored is Reconnect required', () async {
    await stored(pair('old', valid: Duration.zero));
    final _FailingWrites failing = _FailingWrites(store);
    credentials = GitHubCredentials(failing);
    onRefresh = (_) {
      failing.failRecordWrites = true;
      return pair('new');
    };
    expect(
      ((await provider().prepare()) as CredentialReconnectRequired).reason,
      ReconnectReason.lostDuringRefresh,
    );
    expect(provider().credentialsFor('https://github.com/o/r.git'), isNull);
  });

  group('an unconfirmed write (owner, 2026-11-29)', () {
    late _UnconfirmedStore unconfirmed;

    GitHubCredentialProvider over(
      SecureStore store, {
      FutureOr<GitHubTokenPair> Function(String)? refresh,
    }) => GitHubCredentialProvider(
      userId: user,
      credentials: GitHubCredentials(store),
      lock: _InProcessLock(),
      now: () => clock,
      refresh: (String token) async {
        refreshedWith.add(token);
        return (refresh ?? onRefresh)(token);
      },
    );

    setUp(() async {
      unconfirmed = _UnconfirmedStore();
      await GitHubCredentials(unconfirmed).save(
        GitHubCredentialRecord(
          userId: user,
          tokens: pair('old', valid: Duration.zero),
          generation: 3,
        ),
      );
    });

    test('a failed rotation leaves no token usable in this process, and '
        'nothing deleted', () async {
      unconfirmed.failRecordWrites = true;
      final GitHubCredentialProvider c = over(unconfirmed);
      final CredentialUnavailable first =
          await c.prepare() as CredentialUnavailable;
      expect(first.unconfirmed, isTrue);
      expect(refreshedWith, <String>['ghr_old']);
      // The unconfirmed pair is in the store's memory, as Android's
      // preferences keep it, and is never handed out.
      expect(unconfirmed.memory.values.join(), contains('ghu_new'));
      expect(c.credentialsFor('https://github.com/o/r.git'), isNull);

      // Another read or refresh in the same process uses nothing.
      for (final bool force in <bool>[false, true]) {
        final CredentialUnavailable again =
            await c.prepare(force: force) as CredentialUnavailable;
        expect(again.unconfirmed, isTrue);
      }
      final CredentialUnavailable other =
          await over(unconfirmed).prepare() as CredentialUnavailable;
      expect(other.unconfirmed, isTrue);
      expect(refreshedWith, <String>['ghr_old']);
      expect(c.credentialsFor('https://github.com/o/r.git'), isNull);
      // Nothing was deleted: the record may have landed on disk.
      expect(
        unconfirmed.disk.keys,
        contains(GitHubCredentials.recordName(user)),
      );
    });

    test('a token held before the failure is not used after it', () async {
      await GitHubCredentials(unconfirmed).save(
        GitHubCredentialRecord(
          userId: user,
          tokens: pair('valid'),
          generation: 4,
        ),
      );
      final GitHubCredentialProvider c = over(unconfirmed);
      expect(await c.prepare(), isA<CredentialReady>());
      expect(c.credentialsFor('https://github.com/o/r.git'), isNotNull);
      // Some other write of this process is not confirmed.
      unconfirmed.failRecordWrites = true;
      await expectLater(
        GitHubCredentials(unconfirmed).save(
          GitHubCredentialRecord(userId: 7, tokens: pair('x'), generation: 1),
        ),
        throwsA(isA<SecureStoreUnconfirmed>()),
      );
      expect(c.credentialsFor('https://github.com/o/r.git'), isNull);
    });

    test('after a restart, the disk decides: a new pair that landed is used '
        'as it is', () async {
      unconfirmed
        ..failRecordWrites = true
        ..landOnDisk = true;
      await over(unconfirmed).prepare();
      final _UnconfirmedStore restarted = unconfirmed.restart();
      final CredentialReady ready =
          await over(restarted).prepare() as CredentialReady;
      expect(ready.accessToken, 'ghu_new');
      expect(refreshedWith, <String>['ghr_old']); // No second refresh.
      // The marker names the old generation: stale, so it is not an
      // interrupted rotation, and the next refresh clears it.
      expect((await GitHubCredentials(restarted).marker(user))!.generation, 3);
    });

    test('after a restart, an old pair that stayed is tried once, and '
        'refused means Reconnect required', () async {
      unconfirmed.failRecordWrites = true;
      await over(unconfirmed).prepare();
      final _UnconfirmedStore restarted = unconfirmed.restart();
      final CredentialReconnectRequired lost =
          await over(
                restarted,
                refresh: (_) => throw const RefreshRejected('rotated'),
              ).prepare()
              as CredentialReconnectRequired;
      expect(lost.reason, ReconnectReason.lostDuringRefresh);
      expect(refreshedWith, <String>['ghr_old', 'ghr_old']);
    });
  });

  test('a stale marker from a finished refresh is cleared', () async {
    await stored(pair('old', valid: Duration.zero), gen: 5);
    await credentials.setMarker(
      user,
      RefreshMarker(generation: 4, startedAt: clock),
    );
    expect(await provider().prepare(), isA<CredentialReady>());
    expect(await credentials.marker(user), isNull);
  });

  group('across processes', () {
    late FakeGitHub gh;
    late Directory root;
    late String kernel;
    late int refreshes;

    setUpAll(() async {
      final Directory build = Directory.systemTemp.createTempSync(
        'plumo_refresh_child_',
      );
      kernel = p.join(build.path, 'child.dill');
      final ProcessResult compiled = await Process.run(
        dartExecutable(),
        <String>[
          'compile',
          'kernel',
          'test/features/github/support/refresh_child.dart',
          '-o',
          kernel,
        ],
      );
      expect(compiled.exitCode, 0, reason: '${compiled.stderr}');
      addTearDown(() => build.deleteSync(recursive: true));
    });

    setUp(() async {
      gh = await FakeGitHub.start();
      root = Directory.systemTemp.createTempSync('plumo_refresh_');
      refreshes = 0;
      // GitHub's rotation: each refresh token works once.
      final Set<String> used = <String>{};
      gh.on('POST', '/login/oauth/access_token', (FakeRequest r) async {
        final String token = r.form['refresh_token']!;
        if (!used.add(token)) {
          return const FakeReply(
            200,
            json: <String, Object?>{'error': 'bad_refresh_token'},
          );
        }
        refreshes++;
        // Slow enough for both processes to be waiting on the lock.
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return FakeReply(
          200,
          json: <String, Object?>{
            'access_token': 'ghu_r$refreshes',
            'expires_in': 28800,
            'refresh_token': 'ghr_r$refreshes',
            'refresh_token_expires_in': 15897600,
          },
        );
      });
    });

    tearDown(() async {
      await gh.close();
      root.deleteSync(recursive: true);
    });

    String storePath() => p.join(root.path, 'store.json');

    Future<void> seed() => GitHubCredentials(FileSecureStore(storePath())).save(
      GitHubCredentialRecord(
        userId: user,
        generation: 1,
        tokens: GitHubTokenPair(
          accessToken: 'ghu_old',
          accessExpiresAt: DateTime.now().toUtc(),
          refreshToken: 'ghr_old',
          refreshExpiresAt: DateTime.now().toUtc().add(const Duration(days: 9)),
        ),
      ),
    );

    Future<Process> child({bool pause = false}) async {
      final Process process = await Process.start(dartExecutable(), <String>[
        kernel,
        jsonEncode(<String, Object?>{
          'store': storePath(),
          'locks': p.join(root.path, 'locks'),
          'web': 'http://127.0.0.1:${gh.port}',
          'user': user,
          'pauseAfterRefresh': pause,
        }),
      ]);
      unawaited(process.stderr.transform(utf8.decoder).forEach(stderr.write));
      return process;
    }

    Future<Map<String, Object?>> firstLine(Process process) async => jsonDecode(
      await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first,
    ) as Map<String, Object?>;

    test('two processes make one refresh request', () async {
      await seed();
      final List<Process> both = <Process>[await child(), await child()];
      final List<Map<String, Object?>> results = await Future.wait(
        both.map(firstLine),
      );
      for (final Process process in both) {
        expect(await process.exitCode, 0);
      }
      expect(refreshes, 1);
      for (final Map<String, Object?> r in results) {
        expect(r['result'], 'CredentialReady');
        expect(r['token'], 'ghu_r1');
      }
      final GitHubCredentialRecord after = ((await GitHubCredentials(
        FileSecureStore(storePath()),
      ).load(user)) as CredentialFound).record;
      expect(after.generation, 2);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a process killed between GitHub\'s answer and storing it leaves '
        'Reconnect required, and nothing else changed', () async {
      await seed();
      final Process killed = await child(pause: true);
      expect((await firstLine(killed))['event'], 'rotated');
      killed.kill(ProcessSignal.sigkill);
      await killed.exitCode;
      expect(refreshes, 1);

      final Process next = await child();
      final Map<String, Object?> r = await firstLine(next);
      expect(await next.exitCode, 0);
      expect(r['result'], 'CredentialReconnectRequired');
      final GitHubCredentials after = GitHubCredentials(
        FileSecureStore(storePath()),
      );
      expect(await after.load(user), isA<CredentialMissing>());
      expect(await after.marker(user), isNull);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'the file lock is real: a second handle in another process waits',
      () async {
        // Covered by the two-process test above; here the lock alone, through
        // the app's own class, serializes this process's callers.
        final FileAccountLock lock = FileAccountLock(
          folder: Directory(p.join(root.path, 'locks')),
        );
        final List<int> order = <int>[];
        await Future.wait(<Future<void>>[
          for (int i = 0; i < 4; i++)
            lock.hold(user, () async {
              order.add(i);
              await Future<void>.delayed(const Duration(milliseconds: 20));
              order.add(i);
            }),
        ]);
        expect(order, <int>[0, 0, 1, 1, 2, 2, 3, 3]);
      },
    );
  });
}

final class _InProcessLock implements AccountLock {
  _InProcessLock({this.before});

  final Future<void> Function()? before;
  Future<void> _tail = Future<void>.value();

  @override
  Future<T> hold<T>(int userId, Future<T> Function() body) {
    final Future<T> run = _tail.then((_) async {
      await before?.call();
      return body();
    });
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }
}

final class _FailingWrites implements SecureStore {
  _FailingWrites(this.inner);

  final SecureStore inner;
  bool failRecordWrites = false;

  @override
  bool get writesUnconfirmed => inner.writesUnconfirmed;

  @override
  Future<String?> read(String name) => inner.read(name);

  @override
  Future<void> write(String name, String value) {
    if (failRecordWrites && !name.endsWith('/refreshing')) {
      throw const SecureStoreFailure('full');
    }
    return inner.write(name, value);
  }

  @override
  Future<void> delete(String name) => inner.delete(name);
}

/// Models Android's shared preferences behind the patched plugin: a write
/// changes memory first, then the commit may fail unconfirmed, landing on
/// disk or not; from then on the store refuses every call until a restart
/// reloads memory from disk.
final class _UnconfirmedStore implements SecureStore {
  final Map<String, String> memory = <String, String>{};
  final Map<String, String> disk = <String, String>{};
  bool failRecordWrites = false;
  bool landOnDisk = false;
  bool _stopped = false;

  _UnconfirmedStore restart() => _UnconfirmedStore()
    ..memory.addAll(disk)
    ..disk.addAll(disk);

  void _check() {
    if (_stopped) {
      throw const SecureStoreUnconfirmed('stopped until restart');
    }
  }

  @override
  bool get writesUnconfirmed => _stopped;

  @override
  Future<String?> read(String name) async {
    _check();
    return memory[name];
  }

  @override
  Future<void> write(String name, String value) async {
    _check();
    memory[name] = value;
    if (failRecordWrites && !name.endsWith('/refreshing')) {
      if (landOnDisk) {
        disk[name] = value;
      }
      _stopped = true;
      throw const SecureStoreUnconfirmed('commit not confirmed');
    }
    disk[name] = value;
  }

  @override
  Future<void> delete(String name) async {
    _check();
    memory.remove(name);
    disk.remove(name);
  }
}
