import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/sync/data/git/git_worker.dart';
import 'package:plumo/features/sync/data/git/libgit2_direct.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

import '../test/features/sync/support/transport_servers.dart';

/// The Git transport on the real platform (M6, slice 2): timeouts set and
/// read back, how long stalls and unreachable hosts take, TLS refusal, and
/// a push and fetch through a local bare remote, all through the worker.
/// The measured times are printed as PLUMO_TIMEOUT lines and recorded in
/// docs/09-milestones.md.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const TransportTimeouts short = TransportTimeouts(
    connect: Duration(seconds: 3),
    server: Duration(seconds: 3),
  );
  late Directory root;
  const String target = 'vaults/device-test';

  setUpAll(() => setTransportTimeouts(short));

  setUp(() async {
    final Directory tmp = await getTemporaryDirectory();
    root = tmp.createTempSync('plumo_transport_');
    addTearDown(() => root.deleteSync(recursive: true));
  });

  Future<GitWorker> device(String name, String url) async {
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
    await w.setRemote(url);
    return w;
  }

  Future<(FetchOutcome, Duration)> timedFetch(String what, String url) async {
    final GitWorker w = await device('a', url);
    final Stopwatch watch = Stopwatch()..start();
    final FetchOutcome outcome = await w.fetch(target);
    // ignore: avoid_print
    print(
      'PLUMO_TIMEOUT $what ${Platform.operatingSystem} '
      '${watch.elapsedMilliseconds} ms: $outcome',
    );
    return (outcome, watch.elapsed);
  }

  testWidgets('timeouts are set and read back in the app', (_) async {
    expect(transportTimeouts(), short);
  });

  testWidgets('a push and a fetch through a local bare remote', (_) async {
    final String remote = p.join(root.path, 'remote.git');
    g2.Repository.initBasic(path: remote, bare: true).free();
    final GitWorker a = await device('a', remote);
    File(p.join(root.path, 'a', 'Plan.md')).writeAsStringSync('one\r\n');
    final Revision r = await a.prepareResult(
      paths: <String>{'Plan.md'},
      parents: <Revision>[],
      anchor: 'step',
      message: CommitMessages.sync,
    );
    expect(await a.advance(target, expected: null, next: r), isTrue);
    expect(await a.push(target), isA<PushSucceeded>());

    final GitWorker b = await device('b', remote);
    final FetchOutcome fetched = await b.fetch(target);
    expect((fetched as Fetched).remote, r);
  });

  testWidgets('a server that stops answering', (_) async {
    final StallingServer s = await StallingServer.start();
    addTearDown(s.close);
    final (FetchOutcome o, Duration took) = await timedFetch(
      'server-stall',
      'http://127.0.0.1:${s.port}/r.git',
    );
    expect(o, isA<FetchFailed>());
    expect(took, lessThan(const Duration(seconds: 60)));
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('a stalled TLS handshake', (_) async {
    final StallingServer s = await StallingServer.start();
    addTearDown(s.close);
    final (FetchOutcome o, Duration took) = await timedFetch(
      'tls-stall',
      'https://127.0.0.1:${s.port}/r.git',
    );
    expect(o, isA<FetchFailed>());
    expect(took, lessThan(const Duration(seconds: 60)));
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('an unreachable address', (_) async {
    final (FetchOutcome o, Duration took) = await timedFetch(
      'connect',
      'http://10.255.255.1:9/r.git',
    );
    expect(o, isA<FetchFailed>());
    expect(took, lessThan(const Duration(seconds: 60)));
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('a response that starts and then stops', (_) async {
    final PartialResponseServer s = await PartialResponseServer.start();
    addTearDown(s.close);
    final (FetchOutcome o, Duration took) = await timedFetch(
      'partial-response',
      'http://127.0.0.1:${s.port}/r.git',
    );
    expect(o, isA<FetchFailed>());
    expect(took, lessThan(const Duration(seconds: 60)));
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('a host name that does not resolve', (_) async {
    final (FetchOutcome o, Duration took) = await timedFetch(
      'dns',
      'https://plumo-test.invalid/r.git',
    );
    expect(o, isA<FetchFailed>());
    expect(took, lessThan(const Duration(seconds: 60)));
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('an upload the server stops reading', (_) async {
    final UploadStallServer s = await UploadStallServer.start();
    addTearDown(s.close);
    final GitWorker a = await device('a', 'http://127.0.0.1:${s.port}/r.git');
    final Random random = Random(7);
    final Set<String> notes = <String>{};
    for (int i = 0; i < 24; i++) {
      final File f = File(p.join(root.path, 'a', 'big$i.md'));
      f.writeAsBytesSync(<int>[
        for (int b = 0; b < 1 << 20; b++) random.nextInt(256),
      ]);
      notes.add('big$i.md');
    }
    final Revision r = await a.prepareResult(
      paths: notes,
      parents: <Revision>[],
      anchor: 'step',
      message: CommitMessages.sync,
    );
    expect(await a.advance(target, expected: null, next: r), isTrue);
    final Stopwatch watch = Stopwatch()..start();
    final PushOutcome o = await a.push(target);
    // ignore: avoid_print
    print(
      'PLUMO_TIMEOUT upload-stall ${Platform.operatingSystem} '
      '${watch.elapsedMilliseconds} ms, ${s.received} bytes read: $o',
    );
    expect(o, isA<PushUncertain>());
    expect(watch.elapsed, lessThan(const Duration(seconds: 60)));
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('a certificate no platform trusts is refused', (_) async {
    final SelfSignedServer s = await SelfSignedServer.start();
    addTearDown(s.close);
    final (FetchOutcome o, _) = await timedFetch(
      'self-signed',
      'https://127.0.0.1:${s.port}/r.git',
    );
    expect((o as FetchFailed).failure.kind, TransportFailureKind.tls);
    expect(s.requests, 0);
  });
}
