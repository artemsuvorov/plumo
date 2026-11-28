import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_safety.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/domain/remote_scope.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// The app's sync over its vaults (M6, slice 11): Relink offered on the
/// folder a synced vault moved to, and a duplicate made independent from
/// the bound vault (ADR-015, sections 3 and 3a).
void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncServices services;

  setUp(() async {
    fixture = SyncFixture(tempFolder('services').path);
    a = fixture.device('a');
    for (int i = 0; i < 4; i++) {
      writeText(a.folder, 'n$i.md', 'note $i\n');
    }
    expect(
      await a.enabler.enableWithUpload(
        vault: a.vault,
        storage: a.storage,
        remoteUrl: fixture.remote,
      ),
      isA<SyncEnabled>(),
    );
    services = SyncServices(
      bindings: a.bindings,
      records: a.records,
      backends: a.backends,
      vaults: a,
    );
  });

  tearDown(() => services.stopAll());

  test('the folder a synced vault moved to is offered Relink, and syncs '
      'on after it', () async {
    final String to = p.join(fixture.root, 'Moved');
    Directory(a.folder).renameSync(to);
    a.unregister(a.vault.id);
    final VaultId moved = a.register(to);
    // It opens without a binding of its own.
    expect(
      await services.attach(moved, a.storageOfVault(moved), a.hooks),
      isNull,
    );

    final RelinkPreview offer = (await services.relinkOffer(moved))!;
    expect(offer.missing, isEmpty);
    final VaultSync sync = (await services.relink(offer))!;

    writeText(to, 'n0.md', 'changed after the move\n');
    expect(await sync.sync(), isA<SyncDone>());
    final SyncBinding b = (await a.bindings.load()).bindings.single;
    expect(b.vault, moved);
  });

  group('no hosted remote in M6 (owner, 2026-11-29)', () {
    test('only a repository on this device counts', () {
      for (final String url in <String>[
        r'C:\Users\me\remote.git',
        'C:/remote.git',
        '/data/user/0/app/remote.git',
        'file:///C:/remote.git',
      ]) {
        expect(isRemoteOnThisDevice(url), isTrue, reason: url);
      }
      for (final String url in <String>[
        'https://github.com/me/notes.git',
        'http://127.0.0.1:8080/notes.git',
        'ssh://git@github.com/me/notes.git',
        'git@github.com:me/notes.git',
        'git://example.com/notes.git',
        r'\\server\share\notes.git',
        '//server/share/notes.git',
        'file://server/share/notes.git',
        'notes.git',
      ]) {
        expect(isRemoteOnThisDevice(url), isFalse, reason: url);
      }
    });

    test('a vault bound to a hosted remote gets no sync, and no Relink is '
        'offered for it', () async {
      final SyncBinding b = (await a.bindings.load()).bindings.single;
      await a.bindings.save(
        b.copyWith(remoteUrl: 'https://github.com/me/notes.git'),
      );

      expect(await services.attach(a.vault.id, a.storage, a.hooks), isNull);
      expect(services.of(a.vault.id), isNull);

      final String to = p.join(fixture.root, 'Moved');
      Directory(a.folder).renameSync(to);
      a.unregister(a.vault.id);
      expect(await services.relinkOffer(a.register(to)), isNull);
    });
  });

  test(
    'no Relink for a vault that is bound, or for an unrelated one',
    () async {
      expect(await services.relinkOffer(a.vault.id), isNull);
      final String other = p.join(fixture.root, 'Other');
      writeText(other, 'x.md', 'x\n');
      final VaultId unrelated = a.register(other);
      expect(await services.relinkOffer(unrelated), isNull);
    },
  );

  test(
    'a copied folder blocks sync until the copy is made independent',
    () async {
      final String copyPath = p.join(fixture.root, 'Copy');
      for (final String path in listing(a.folder)) {
        final File f = File(p.join(a.folder, path));
        if (f.statSync().type == FileSystemEntityType.file) {
          writeBytes(copyPath, path, f.readAsBytesSync());
        }
      }
      final VaultId copy = a.register(copyPath);
      final VaultSync sync = (await services.attach(
        a.vault.id,
        a.storage,
        a.hooks,
      ))!;

      final SyncOutcome blocked = await sync.sync();
      expect(
        (blocked as SyncNotStarted).detail,
        isA<BindingDuplicated>().having(
          (BindingDuplicated d) => d.vaults,
          'vaults',
          contains(copy),
        ),
      );

      await services.makeIndependent(copy);
      expect(await sync.sync(), isA<SyncDone>());
    },
  );
}
