import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/data/git/git_transport.dart';
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';
import 'package:plumo/features/sync/data/git/git_worker.dart';
import 'package:plumo/features/sync/data/git/libgit2_direct.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

import '../../support/socket_tests.dart';
import '../../support/git_fixtures.dart';
import '../../support/transport_servers.dart';

const String target = 'vaults/transport-test';

/// Short timeouts for this test process (libgit2's options are global;
/// the workers keep values a process has set).
const TransportTimeouts testTimeouts = TransportTimeouts(
  connect: Duration(seconds: 3),
  server: Duration(seconds: 3),
);

final class _Secret implements CredentialProvider {
  const _Secret();

  static const Credential credential = Credential(
    user: 'plumo-test',
    secret: 'not-a-real-token-1234',
  );

  @override
  Credential? credentialsFor(String remoteUrl) => credential;
}

void main() {
  late Directory root;
  late String remote;

  setUpAll(() => setTransportTimeouts(testTimeouts));

  setUp(() {
    root = tempFolder('transport');
    remote = p.join(root.path, 'remote.git');
    g2.Repository.initBasic(path: remote, bare: true).free();
  });

  /// One device: a vault and its repository, with `origin` at [url].
  Future<(GitWorker, String)> device(String name, {String? url}) async {
    final String vault = p.join(root.path, name);
    Directory(vault).createSync();
    final GitWorker w = await GitWorker.open(
      GitRepositoryLocation(
        gitDir: p.join(root.path, 'sync', '$name.git'),
        vaultRoot: vault,
        target: target,
      ),
      create: true,
    );
    addTearDown(w.close);
    await w.setRemote(url ?? remote);
    return (w, vault);
  }

  Future<Revision> record(GitWorker w, Set<String> paths) async {
    final Revision? before = await w.revisionOf(target);
    final Revision next = await w.prepareResult(
      paths: paths,
      parents: <Revision>[?before],
      anchor: 'step',
      message: CommitMessages.sync,
    );
    expect(await w.advance(target, expected: before, next: next), isTrue);
    await w.dropAnchor('step');
    return next;
  }

  String? remoteTip() {
    final g2.Repository r = g2.Repository.openBare(remote);
    try {
      final String ref = GitRefs.target(target);
      return r.references.contains(ref)
          ? g2.Reference.lookup(repo: r, name: ref).target.sha
          : null;
    } finally {
      r.free();
    }
  }

  group('push and fetch', () {
    test('a first push lands, and another device fetches it', () async {
      final (GitWorker a, String vaultA) = await device('a');
      writeText(vaultA, 'Plan.md', 'one\n');
      final Revision r = await record(a, <String>{'Plan.md'});

      expect(await a.push(target), isA<PushSucceeded>());
      expect(remoteTip(), r.id);

      final (GitWorker b, _) = await device('b');
      final List<int> progress = <int>[];
      final FetchOutcome fetched = await b.fetch(
        target,
        onProgress: (int received, _) => progress.add(received),
      );
      expect(fetched, isA<Fetched>());
      expect((fetched as Fetched).remote, r);
    });

    test('fetching a target the remote does not have yet finds none', () async {
      final (GitWorker a, _) = await device('a');

      final FetchOutcome outcome = await a.fetch(target);

      expect(outcome, isA<Fetched>());
      expect((outcome as Fetched).remote, isNull);
    });

    test('a push the remote is ahead of is refused, never forced', () async {
      final (GitWorker a, String vaultA) = await device('a');
      final (GitWorker b, String vaultB) = await device('b');
      writeText(vaultA, 'a.md', 'a\n');
      final Revision ra = await record(a, <String>{'a.md'});
      expect(await a.push(target), isA<PushSucceeded>());
      writeText(vaultB, 'b.md', 'b\n');
      await record(b, <String>{'b.md'});

      final PushOutcome outcome = await b.push(target);

      expect(outcome, isA<PushRefused>());
      expect(remoteTip(), ra.id, reason: 'the remote kept its revision');
    });
  });

  group('cancellation', () {
    test('a fetch stops at a progress callback; refs stay; a retry '
        'completes', () async {
      // Deterministic: the callback cancels itself on its second report,
      // run directly in this isolate.
      final (GitWorker a, String vaultA) = await device('a');
      final Set<String> notes = <String>{
        for (int i = 0; i < 300; i++) 'n$i.md',
      };
      for (final String n in notes) {
        writeText(vaultA, n, '$n ${'x' * 40}\n');
      }
      final Revision r = await record(a, notes);
      expect(await a.push(target), isA<PushSucceeded>());

      final String vaultB = p.join(root.path, 'b');
      Directory(vaultB).createSync();
      final GitVaultRepository b = GitVaultRepository.create(
        gitDir: p.join(root.path, 'sync', 'b.git'),
        vaultRoot: vaultB,
        target: target,
      );
      addTearDown(b.close);
      b.setRemote(remote);
      int reports = 0;

      final FetchOutcome cancelled = fetchTarget(
        b,
        target,
        cancelled: () => reports >= 2,
        onProgress: (_, _) => reports++,
      );

      expect(cancelled, isA<FetchCancelled>());
      expect(fetchedRevision(b, target), isNull, reason: 'refs unchanged');
      final FetchOutcome retried = fetchTarget(
        b,
        target,
        cancelled: () => false,
      );
      expect((retried as Fetched).remote, r);
    });

    test('a fetch cancelled before it starts does nothing', () async {
      final (GitWorker a, _) = await device('a');
      final TransferCancellation c = TransferCancellation();
      expect(c.cancel(), isTrue);

      expect(await a.fetch(target, cancellation: c), isA<FetchCancelled>());
    });

    test('a push cancelled before it starts sends nothing', () async {
      final (GitWorker a, String vaultA) = await device('a');
      writeText(vaultA, 'a.md', 'a\n');
      await record(a, <String>{'a.md'});
      final TransferCancellation c = TransferCancellation()..cancel();

      final PushOutcome outcome = await a.push(target, cancellation: c);

      expect(outcome, isA<PushNotStarted>());
      expect((outcome as PushNotStarted).cancelled, isTrue);
      expect(remoteTip(), isNull);
    });

    test('a started push cannot be cancelled', () async {
      final (GitWorker a, String vaultA) = await device('a');
      writeText(vaultA, 'a.md', 'a\n');
      final Revision r = await record(a, <String>{'a.md'});
      final TransferCancellation c = TransferCancellation();

      final PushOutcome outcome = await a.push(target, cancellation: c);

      expect(outcome, isA<PushSucceeded>());
      expect(c.pushStarted, isTrue);
      expect(c.cancel(), isFalse, reason: 'too late once started');
      expect(remoteTip(), r.id);
    });

    test('a cancel while the server stalls takes effect only when the '
        'transport gives up', () async {
      final StallingServer server = await StallingServer.start();
      addTearDown(server.close);
      final (GitWorker a, _) = await device(
        'a',
        url: 'http://127.0.0.1:${server.port}/r.git',
      );
      final TransferCancellation c = TransferCancellation();
      final Stopwatch watch = Stopwatch()..start();

      final Future<FetchOutcome> fetching = a.fetch(target, cancellation: c);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(c.cancel(), isTrue);
      final FetchOutcome outcome = await fetching;
      watch.stop();

      // No progress callback runs while the server is silent, so the
      // cancel waits for the server timeout (a phase that cannot be
      // cancelled; M6, clarifications).
      expect(outcome, isA<FetchCancelled>());
      expect(watch.elapsed, greaterThan(const Duration(seconds: 2)));
      expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
    }, skip: skipSocketsOnLinux);
  });

  group('uncertain push outcomes', () {
    test(
      'a connection dropped during a push is uncertain, not failed',
      () async {
        final ClosingServer server = await ClosingServer.start();
        addTearDown(server.close);
        final (GitWorker a, String vaultA) = await device(
          'a',
          url: 'http://127.0.0.1:${server.port}/r.git',
        );
        writeText(vaultA, 'a.md', 'a\n');
        await record(a, <String>{'a.md'});

        final PushOutcome outcome = await a.push(target);

        expect(outcome, isA<PushUncertain>());
        expect(
          (outcome as PushUncertain).failure.kind,
          TransportFailureKind.connection,
          reason: '$outcome',
        );
      },
    );

    test(
      'a stalled push is uncertain once the server timeout ends it',
      () async {
        final StallingServer server = await StallingServer.start();
        addTearDown(server.close);
        final (GitWorker a, String vaultA) = await device(
          'a',
          url: 'http://127.0.0.1:${server.port}/r.git',
        );
        writeText(vaultA, 'a.md', 'a\n');
        await record(a, <String>{'a.md'});

        expect(await a.push(target), isA<PushUncertain>());
      },
    );
  }, skip: skipSocketsOnLinux);

  group('timeouts and failures', () {
    Future<(FetchOutcome, Duration)> fetchFrom(
      String url, {
      CredentialProvider credentials = const NoCredentials(),
    }) async {
      final (GitWorker a, _) = await device('a', url: url);
      final Stopwatch watch = Stopwatch()..start();
      final FetchOutcome outcome = await a.fetch(
        target,
        credentials: credentials,
      );
      return (outcome, watch.elapsed);
    }

    test(
      'a server that stops answering fails within the server timeout',
      () async {
        final StallingServer server = await StallingServer.start();
        addTearDown(server.close);

        final (FetchOutcome outcome, Duration took) = await fetchFrom(
          'http://127.0.0.1:${server.port}/r.git',
        );

        // ignore: avoid_print
        print(
          'PLUMO_TIMEOUT server-stall ${Platform.operatingSystem} '
          '${took.inMilliseconds} ms: $outcome',
        );
        expect(outcome, isA<FetchFailed>());
        expect(
          (outcome as FetchFailed).failure.kind,
          TransportFailureKind.connection,
        );
        // A timeout, not an immediate failure; WinHTTP's timers are
        // approximate (2.47 s once under load for 3 s).
        expect(took, greaterThan(const Duration(seconds: 1)));
        expect(outcome.failure.message.toLowerCase(), contains('timed out'));
        expect(took, lessThan(const Duration(seconds: 15)));
      },
    );

    test('a response that starts and then stops fails within the server '
        'timeout', () async {
      final PartialResponseServer server = await PartialResponseServer.start();
      addTearDown(server.close);

      final (FetchOutcome outcome, Duration took) = await fetchFrom(
        'http://127.0.0.1:${server.port}/r.git',
      );

      // ignore: avoid_print
      print(
        'PLUMO_TIMEOUT partial-response ${Platform.operatingSystem} '
        '${took.inMilliseconds} ms: $outcome',
      );
      expect(outcome, isA<FetchFailed>());
      expect(took, lessThan(const Duration(seconds: 15)));
    });

    test('an upload the server stops reading fails within the server '
        'timeout, as an uncertain push', () async {
      final UploadStallServer server = await UploadStallServer.start();
      addTearDown(server.close);
      final (GitWorker a, String vaultA) = await device(
        'a',
        url: 'http://127.0.0.1:${server.port}/r.git',
      );
      // Incompressible content, more than a loopback connection buffers.
      final Random random = Random(7);
      final Set<String> notes = <String>{};
      for (int i = 0; i < 24; i++) {
        final String path = 'big$i.md';
        writeBytes(vaultA, path, <int>[
          for (int b = 0; b < 1 << 20; b++) random.nextInt(256),
        ]);
        notes.add(path);
      }
      await record(a, notes);
      final Stopwatch watch = Stopwatch()..start();

      final PushOutcome outcome = await a.push(target);
      watch.stop();

      // ignore: avoid_print
      print(
        'PLUMO_TIMEOUT upload-stall ${Platform.operatingSystem} '
        '${watch.elapsedMilliseconds} ms, ${server.received} bytes read: '
        '$outcome',
      );
      expect(outcome, isA<PushUncertain>());
      expect(watch.elapsed, lessThan(const Duration(seconds: 30)));
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('a stalled TLS handshake is measured, not assumed', () async {
      final StallingServer server = await StallingServer.start();
      addTearDown(server.close);

      final (FetchOutcome outcome, Duration took) = await fetchFrom(
        'https://127.0.0.1:${server.port}/r.git',
      );

      // Recorded in docs/09-milestones.md (M6, slice 2) from this line.
      // ignore: avoid_print
      print(
        'PLUMO_TIMEOUT tls-stall ${Platform.operatingSystem} '
        '${took.inMilliseconds} ms: $outcome',
      );
      expect(outcome, isA<FetchFailed>());
      expect(took, lessThan(const Duration(seconds: 60)));
    });

    test('an unreachable address fails within the connect timeout', () async {
      // A non-routable address: the connection is never answered, or the
      // network refuses it at once. Either way it must not hang.
      final (FetchOutcome outcome, Duration took) = await fetchFrom(
        'http://10.255.255.1:9/r.git',
      );

      // ignore: avoid_print
      print(
        'PLUMO_TIMEOUT connect ${Platform.operatingSystem} '
        '${took.inMilliseconds} ms: $outcome',
      );
      expect(outcome, isA<FetchFailed>());
      expect(
        (outcome as FetchFailed).failure.kind,
        anyOf(TransportFailureKind.connection, TransportFailureKind.offline),
      );
      expect(took, lessThan(const Duration(seconds: 15)));
    });

    test(
      'a certificate no platform trusts is refused before any request',
      () async {
        final SelfSignedServer server = await SelfSignedServer.start();
        addTearDown(server.close);

        final (FetchOutcome outcome, _) = await fetchFrom(
          'https://127.0.0.1:${server.port}/r.git',
        );

        expect(outcome, isA<FetchFailed>());
        expect((outcome as FetchFailed).failure.kind, TransportFailureKind.tls);
        expect(server.requests, 0);
      },
    );

    test('refused credentials are an authentication failure, and the '
        'secret never appears', () async {
      final UnauthorizedServer server = await UnauthorizedServer.start();
      addTearDown(server.close);

      final (FetchOutcome outcome, _) = await fetchFrom(
        'http://127.0.0.1:${server.port}/r.git',
        credentials: const _Secret(),
      );

      expect(outcome, isA<FetchFailed>());
      final TransportFailure failure = (outcome as FetchFailed).failure;
      expect(failure.kind, TransportFailureKind.authentication);
      expect(failure.message, isNot(contains(_Secret.credential.secret)));
      expect(server.authorizations, isNotEmpty, reason: 'it was asked');
    });

    test(
      'a host name that does not resolve in time, or at all, fails',
      () async {
        // With this file's 3 s timeouts, resolving can itself time out (the
        // DNS-stall case): then it is a connection failure, else offline.
        final (FetchOutcome outcome, Duration took) = await fetchFrom(
          'https://plumo-test.invalid/r.git',
        );

        // ignore: avoid_print
        print(
          'PLUMO_TIMEOUT dns ${Platform.operatingSystem} '
          '${took.inMilliseconds} ms: $outcome',
        );
        expect(outcome, isA<FetchFailed>());
        expect(
          (outcome as FetchFailed).failure.kind,
          anyOf(TransportFailureKind.offline, TransportFailureKind.connection),
          reason: '$outcome',
        );
        expect(took, lessThan(const Duration(seconds: 15)));
      },
    );
  }, skip: skipSocketsOnLinux);

  group('classification', () {
    TransportFailureKind kindOf(String message, [String? klass]) =>
        classifyFailure(
          Libgit2CallFailed('testing', -1, klass ?? 'GIT_ERROR_NONE', message),
          null,
        ).kind;

    test('host names in a message do not decide the kind', () {
      expect(
        kindOf("failed to connect to 'ssl-test.example.com': refused"),
        TransportFailureKind.connection,
      );
    });

    test('each platform words its failures differently', () {
      expect(
        kindOf('The server name or address could not be resolved'),
        TransportFailureKind.offline,
      );
      expect(
        kindOf('failed to resolve address for x.invalid: No such host'),
        TransportFailureKind.offline,
      );
      expect(
        kindOf(
          'failed to receive response: The server returned an invalid or '
              'unrecognized response',
          'GIT_ERROR_OS',
        ),
        TransportFailureKind.connection,
      );
      expect(
        kindOf('SSL error: syscall failure: Try again', 'GIT_ERROR_SSL'),
        TransportFailureKind.connection,
      );
      expect(
        kindOf('the SSL certificate is invalid', 'GIT_ERROR_SSL'),
        TransportFailureKind.tls,
      );
      expect(
        kindOf('unexpected http status code: 401', 'GIT_ERROR_HTTP'),
        TransportFailureKind.authentication,
      );
      expect(
        kindOf('failed to write pack: No space left on device', 'GIT_ERROR_OS'),
        TransportFailureKind.disk,
      );
    });

    test('a secret in a message is taken out', () {
      final TransportFailure f = classifyFailure(
        const Libgit2CallFailed(
          'testing',
          -1,
          'GIT_ERROR_HTTP',
          'auth failed for not-a-real-token-1234',
        ),
        _Secret.credential,
      );
      expect(f.message, isNot(contains('not-a-real-token-1234')));
    });
  });
}
