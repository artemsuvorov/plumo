import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/github/application/device_authorization.dart';
import 'package:plumo/features/github/data/github_api.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/data/github_oauth.dart';
import 'package:plumo/features/github/domain/github_models.dart';

import '../support/fake_github.dart';

/// The device flow (M7, slice 3; ADR-017, section 1) against a fake GitHub,
/// with time injected: waits advance a clock instead of sleeping.
void main() {
  late FakeGitHub gh;
  late GitHubHttp http;
  late DateTime clock;
  late List<Duration> waits;
  const GitHubAppConfig app = GitHubAppConfig(
    clientId: 'Iv1.testclient',
    slug: 'plumo-test',
  );

  setUp(() async {
    gh = await FakeGitHub.start();
    http = GitHubHttp(timeout: const Duration(seconds: 2));
    clock = DateTime.utc(2026, 11, 29, 12);
    waits = <Duration>[];
  });

  tearDown(() async {
    http.close();
    await gh.close();
  });

  DateTime now() => clock;

  DeviceAuthorization authorization({void Function(Duration)? onWait}) =>
      DeviceAuthorization(
        oauth: GitHubOAuth(http, app: app, endpoints: gh.endpoints, now: now),
        api: GitHubApi(http, endpoints: gh.endpoints),
        now: now,
        wait: (Duration d) async {
          waits.add(d);
          clock = clock.add(d);
          onWait?.call(d);
        },
      );

  void codeIs({String? uri, int interval = 5, int expiresIn = 900}) {
    gh.on('POST', '/login/device/code', (_) {
      return FakeReply(
        200,
        json: <String, Object?>{
          'device_code': 'dc-secret-1',
          'user_code': 'WDJB-MJHT',
          'verification_uri': uri ?? gh.endpoints.verificationUri.toString(),
          'expires_in': expiresIn,
          'interval': interval,
        },
      );
    });
  }

  void pollsAre(List<Map<String, Object?>> answers) {
    int i = 0;
    gh.on('POST', '/login/oauth/access_token', (_) {
      final Map<String, Object?> a =
          answers[i < answers.length ? i : answers.length - 1];
      i++;
      return FakeReply(200, json: a);
    });
  }

  Map<String, Object?> granted({bool refresh = true}) => <String, Object?>{
    'access_token': 'ghu_access0123456789',
    'expires_in': 28800,
    if (refresh) 'refresh_token': 'ghr_refresh0123456789',
    if (refresh) 'refresh_token_expires_in': 15897600,
    'token_type': 'bearer',
  };

  void userIs() {
    gh.on('GET', '/api/user', (_) {
      return const FakeReply(
        200,
        json: <String, Object?>{'id': 583231, 'login': 'octocat'},
      );
    });
  }

  test('the code is requested with the client ID and offline_access only, '
      'and the token after approval', () async {
    codeIs();
    pollsAre(<Map<String, Object?>>[
      <String, Object?>{'error': 'authorization_pending'},
      <String, Object?>{'error': 'authorization_pending'},
      granted(),
    ]);
    userIs();
    DeviceCode? shown;
    final DeviceAuthorizationOutcome o = await authorization().run(
      onCode: (DeviceCode c) => shown = c,
    );
    expect(shown!.userCode, 'WDJB-MJHT');
    expect(shown!.verificationUri, gh.endpoints.verificationUri);
    expect(shown!.expiresAt, DateTime.utc(2026, 11, 29, 12, 15));
    expect('$shown', isNot(contains('dc-secret-1')));

    final DeviceAuthorized ok = o as DeviceAuthorized;
    expect(ok.user, const GitHubUser(id: 583231, login: 'octocat'));
    expect(ok.tokens.accessToken, 'ghu_access0123456789');
    expect(ok.tokens.refreshToken, 'ghr_refresh0123456789');
    expect(
      ok.tokens.accessExpiresAt,
      DateTime.utc(2026, 11, 29, 12, 0, 15).add(const Duration(hours: 8)),
    );
    expect('${ok.tokens}', isNot(contains('ghu_')));

    expect(gh.to('POST', '/login/device/code').single.form, <String, String>{
      'client_id': 'Iv1.testclient',
      'scope': 'offline_access',
    });
    for (final FakeRequest p in gh.to('POST', '/login/oauth/access_token')) {
      expect(p.form, <String, String>{
        'client_id': 'Iv1.testclient',
        'device_code': 'dc-secret-1',
        'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      });
      expect(p.headers['accept'], 'application/json');
    }
    expect(waits, <Duration>[
      for (int i = 0; i < 3; i++) const Duration(seconds: 5),
    ]);
    expect(gh.to('GET', '/api/user').single.bearer, 'ghu_access0123456789');
  });

  test('no client secret is ever sent', () async {
    codeIs();
    pollsAre(<Map<String, Object?>>[granted()]);
    userIs();
    await authorization().run(onCode: (_) {});
    for (final FakeRequest r in gh.requests) {
      expect(r.body, isNot(contains('client_secret')));
    }
  });

  test('slow_down takes the new interval from then on', () async {
    codeIs();
    pollsAre(<Map<String, Object?>>[
      <String, Object?>{'error': 'slow_down', 'interval': 10},
      <String, Object?>{'error': 'authorization_pending'},
      granted(),
    ]);
    userIs();
    await authorization().run(onCode: (_) {});
    expect(waits, const <Duration>[
      Duration(seconds: 5),
      Duration(seconds: 10),
      Duration(seconds: 10),
    ]);
  });

  test('a verification page that is not exactly GitHub\'s aborts before '
      'any code is shown', () async {
    codeIs(uri: 'https://github.com.evil.example/login/device');
    bool shown = false;
    final DeviceAuthorizationOutcome o = await authorization().run(
      onCode: (_) => shown = true,
    );
    expect(o, isA<DeviceAuthorizationFailed>());
    expect(shown, isFalse);
    expect(gh.to('POST', '/login/oauth/access_token'), isEmpty);
  });

  test(
    'a grant without a refresh token is refused, and nothing is kept',
    () async {
      codeIs();
      pollsAre(<Map<String, Object?>>[granted(refresh: false)]);
      userIs();
      final DeviceAuthorizationFailed f = await authorization().run(
        onCode: (_) {},
      ) as DeviceAuthorizationFailed;
      expect(f.retry, isFalse);
      expect(f.reason, contains('Expire user authorization tokens'));
      expect(gh.to('GET', '/api/user'), isEmpty);
    },
  );

  test('denied, expired by GitHub, and expired by the clock', () async {
    codeIs();
    pollsAre(<Map<String, Object?>>[
      <String, Object?>{'error': 'access_denied'},
    ]);
    expect(
      await authorization().run(onCode: (_) {}),
      isA<DeviceAuthorizationDenied>(),
    );

    pollsAre(<Map<String, Object?>>[
      <String, Object?>{'error': 'expired_token'},
    ]);
    expect(
      await authorization().run(onCode: (_) {}),
      isA<DeviceAuthorizationExpired>(),
    );

    codeIs(expiresIn: 12);
    pollsAre(<Map<String, Object?>>[
      <String, Object?>{'error': 'authorization_pending'},
    ]);
    final int before = gh.to('POST', '/login/oauth/access_token').length;
    expect(
      await authorization().run(onCode: (_) {}),
      isA<DeviceAuthorizationExpired>(),
    );
    // Polls at 5 s and 10 s; at 15 s the code has expired, and no poll.
    expect(gh.to('POST', '/login/oauth/access_token').length - before, 2);
  });

  test('every documented error code, and an unknown one', () async {
    final Map<String, bool> retry = <String, bool>{
      'device_flow_disabled': false,
      'incorrect_client_credentials': false,
      'unsupported_grant_type': false,
      'incorrect_device_code': true,
      'unverified_user_email': true,
      'something_new': true,
    };
    codeIs();
    for (final MapEntry<String, bool> e in retry.entries) {
      pollsAre(<Map<String, Object?>>[
        <String, Object?>{'error': e.key},
      ]);
      final DeviceAuthorizationOutcome o = await authorization().run(
        onCode: (_) {},
      );
      expect(o, isA<DeviceAuthorizationFailed>(), reason: e.key);
      expect((o as DeviceAuthorizationFailed).retry, e.value, reason: e.key);
    }
  });

  test(
    'device flow turned off is reported when the code is requested',
    () async {
      gh.on('POST', '/login/device/code', (_) {
        return const FakeReply(
          200,
          json: <String, Object?>{'error': 'device_flow_disabled'},
        );
      });
      final DeviceAuthorizationFailed f = await authorization().run(
        onCode: (_) {},
      ) as DeviceAuthorizationFailed;
      expect(f.retry, isFalse);
      expect(f.reason, contains('Enable Device Flow'));
    },
  );

  test(
    'Cancel stops polling at once, and a later approval is not kept',
    () async {
      codeIs();
      pollsAre(<Map<String, Object?>>[
        <String, Object?>{'error': 'authorization_pending'},
      ]);
      late DeviceAuthorization a;
      int waited = 0;
      a = authorization(
        onWait: (_) {
          if (++waited == 2) {
            a.cancel();
          }
        },
      );
      expect(await a.run(onCode: (_) {}), isA<DeviceAuthorizationCancelled>());
      expect(gh.to('POST', '/login/oauth/access_token'), hasLength(1));
    },
  );

  test(
    'network failures while polling are retried until the code expires',
    () async {
      codeIs(expiresIn: 30);
      int n = 0;
      gh.on('POST', '/login/oauth/access_token', (_) {
        n++;
        return n < 3 ? const FakeReply(503) : FakeReply(200, json: granted());
      });
      userIs();
      expect(
        await authorization().run(onCode: (_) {}),
        isA<DeviceAuthorized>(),
      );
    },
  );

  test('an attempt runs once; a new attempt asks for a new code', () async {
    codeIs();
    pollsAre(<Map<String, Object?>>[
      <String, Object?>{'error': 'access_denied'},
    ]);
    final DeviceAuthorization a = authorization();
    await a.run(onCode: (_) {});
    expect(() => a.run(onCode: (_) {}), throwsStateError);
    await authorization().run(onCode: (_) {});
    expect(gh.to('POST', '/login/device/code'), hasLength(2));
  });

  group('refresh', () {
    GitHubOAuth oauth() =>
        GitHubOAuth(http, app: app, endpoints: gh.endpoints, now: now);

    test('sends the refresh token and client ID, no secret, and returns '
        'the rotated pair', () async {
      pollsAre(<Map<String, Object?>>[
        <String, Object?>{
          ...granted(),
          'access_token': 'ghu_new',
          'refresh_token': 'ghr_new',
        },
      ]);
      final GitHubTokenPair p = await oauth().refresh('ghr_old');
      expect(p.accessToken, 'ghu_new');
      expect(p.refreshToken, 'ghr_new');
      expect(gh.requests.single.form, <String, String>{
        'client_id': 'Iv1.testclient',
        'grant_type': 'refresh_token',
        'refresh_token': 'ghr_old',
      });
    });

    test('bad_refresh_token is rejected for good', () async {
      pollsAre(<Map<String, Object?>>[
        <String, Object?>{'error': 'bad_refresh_token'},
      ]);
      expect(() => oauth().refresh('ghr_old'), throwsA(isA<RefreshRejected>()));
    });

    test('a refresh without a new refresh token is rejected', () async {
      pollsAre(<Map<String, Object?>>[granted(refresh: false)]);
      expect(() => oauth().refresh('ghr_old'), throwsA(isA<RefreshRejected>()));
    });
  });
}
