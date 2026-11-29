import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/data/json_sync_bindings.dart';
import 'package:plumo/features/sync/domain/remote_access.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/domain/sync_backend.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/socket_tests.dart';
import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';
import '../support/transport_servers.dart';

/// The sync step asks for credentials before every transfer (M7; ADR-017,
/// sections 4 and 8), and stops without touching the vault when the remote
/// cannot be reached.
void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncBinding bound;

  setUp(() async {
    fixture = SyncFixture(tempFolder('access').path);
    a = fixture.device('a');
    writeText(a.folder, 'Plan.md', 'one\n');
    bound = ((await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    )) as SyncEnabled).binding;
  });

  test('a blocked remote stops the step before its fetch, with the vault '
      'and the remote unchanged', () async {
    writeText(a.folder, 'Plan.md', 'two\n');
    final String? tip = fixture.remoteTip(bound.target);
    final _Access access = _Access(
      const RemoteAccessBlocked(
        RemoteAccessProblem.reconnectRequired,
        'Reconnect GitHub.',
      ),
    );
    final SyncOutcome o = await a
        .step(access: access)
        .run((await a.bindings.load()).bindings.single);
    expect(o, isA<SyncNotStarted>());
    final SyncNotStarted stop = o as SyncNotStarted;
    expect(stop.reason, SyncStopReason.remoteAccess);
    expect(
      (stop.detail! as RemoteAccessBlocked).problem,
      RemoteAccessProblem.reconnectRequired,
    );
    expect(fixture.remoteTip(bound.target), tip);
    expect(File('${a.folder}/Plan.md').readAsStringSync(), 'two\n');
  });

  test('credentials are prepared for the fetch and the push, and asked for '
      'the remote URL', () async {
    writeText(a.folder, 'Plan.md', 'two\n');
    final _Recording credentials = _Recording();
    final _Access access = _Access(RemoteAccessReady(credentials));
    expect(
      await a
          .step(access: access)
          .run((await a.bindings.load()).bindings.single),
      isA<SyncDone>(),
    );
    expect(access.forced, <bool>[false, false]);
    expect(credentials.asked, <String>[fixture.remote, fixture.remote]);
  });

  test('a refused credential is prepared again by force, and the fetch '
      'runs once more', () async {
    final UnauthorizedServer server = await UnauthorizedServer.start();
    addTearDown(server.close);
    final String url = 'http://127.0.0.1:${server.port}/r.git';
    final SyncBinding moved = bound.copyWith(remoteUrl: url);
    await a.bindings.save(moved);
    final SyncBackend backend = await a.backends.open(moved);
    await backend.setRemote(url);
    await backend.close();

    final _Access access = _Access(
      const RemoteAccessReady(_Fixed(Credential(user: 'u', secret: 'p'))),
      diagnosis: const RemoteDiagnosis('Plumo can no longer reach o/r.'),
    );
    final SyncOutcome o = await a
        .step(access: access)
        .run((await a.bindings.load()).bindings.single);
    expect(access.forced, <bool>[false, true]);
    expect(
      (o as SyncTransportFailed).failure.kind,
      TransportFailureKind.authentication,
    );
    expect(server.authorizations, isNotEmpty);
    // The provider was asked why, once, after the second refusal.
    expect(access.diagnosed, <TransportFailureKind>[
      TransportFailureKind.authentication,
    ]);
    expect(o.diagnosis!.message, 'Plumo can no longer reach o/r.');
    expect(server.authorizations.join(), isNot(contains('p@')));
  }, skip: skipSocketsOnLinux);

  test('the local rule reaches only remotes on this device, never a hosted '
      'binding', () {
    const LocalRemoteAccess local = LocalRemoteAccess();
    expect(local.reaches(bound), isTrue);
    expect(
      local.reaches(bound.copyWith(remoteUrl: 'https://github.com/o/r.git')),
      isFalse,
    );
    expect(
      local.reaches(
        bound.copyWith(
          hosted: const HostedRemote(
            provider: 'github',
            accountId: 1,
            repositoryId: 2,
            displayName: 'o/r',
          ),
        ),
      ),
      isFalse,
    );
  });

  test(
    'a hosted reference is kept with the binding, and never a secret',
    () async {
      const HostedRemote hosted = HostedRemote(
        provider: 'github',
        accountId: 583231,
        repositoryId: 1296269,
        displayName: 'octocat/notes',
      );
      await a.bindings.save(bound.copyWith(hosted: hosted));
      final JsonSyncBindings again = JsonSyncBindings(a.bindings.folder);
      final SyncBinding read = (await again.load()).bindings.single;
      expect(read.hosted, hosted);
      expect(read, bound.copyWith(hosted: hosted));
      final String text = File(
        '${a.bindings.folder.path}/${bound.bindingId}.binding.json',
      ).readAsStringSync();
      expect(text, contains('"repository": 1296269'));
      expect(text, isNot(contains('gh')));
    },
  );

  test('a binding written before M7 reads with no hosted remote', () async {
    final SyncBinding read = (await a.bindings.load()).bindings.single;
    expect(read.hosted, isNull);
    expect(read.vault, a.vault.id);
    expect(StableVaultId.isValid(read.vaultId.value), isTrue);
    expect(read.vault, isA<VaultId>());
  });
}

final class _Access implements RemoteAccess {
  _Access(this.state, {this.diagnosis});

  final RemoteAccessState state;
  final RemoteDiagnosis? diagnosis;
  final List<bool> forced = <bool>[];
  final List<TransportFailureKind> diagnosed = <TransportFailureKind>[];

  @override
  Future<RemoteDiagnosis?> diagnose(
    SyncBinding binding,
    TransportFailure failure,
  ) async {
    diagnosed.add(failure.kind);
    return diagnosis;
  }

  @override
  bool reaches(SyncBinding binding) => true;

  @override
  Future<RemoteAccessState> prepare(
    SyncBinding binding, {
    bool force = false,
  }) async {
    forced.add(force);
    return state;
  }
}

final class _Recording implements CredentialProvider {
  final List<String> asked = <String>[];

  @override
  Credential? credentialsFor(String remoteUrl) {
    asked.add(remoteUrl);
    return null;
  }
}

final class _Fixed implements CredentialProvider {
  const _Fixed(this.credential);

  final Credential credential;

  @override
  Credential? credentialsFor(String remoteUrl) => credential;
}
