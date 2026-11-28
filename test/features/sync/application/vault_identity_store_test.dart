import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';

import '../support/git_fixtures.dart';

void main() {
  late Directory vault;
  late LocalVaultStorage storage;
  const StableVaultId id = StableVaultId(
    '0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10',
  );

  setUp(() {
    vault = Directory(p.join(tempFolder('identity').path, 'Garden'))
      ..createSync();
    storage = LocalVaultStorage(vault.path);
  });

  test('a folder without an identity has none', () async {
    expect(await readVaultIdentity(storage), isA<IdentityMissing>());
  });

  test('writing creates .plumo/ and touches nothing else', () async {
    writeText(vault.path, 'Plan.md', '# Plan\n');

    await writeVaultIdentity(storage, const VaultIdentity(id));

    expect(listing(vault.path), <String>[
      '.plumo',
      '.plumo/vault.json',
      'Plan.md',
    ]);
    final IdentityRead read = await readVaultIdentity(storage);
    expect((read as IdentityFound).identity.vaultId, id);
  });

  group('the identity check', () {
    test('matches the folder that carries the ID', () async {
      await writeVaultIdentity(storage, const VaultIdentity(id));

      expect(await checkVaultIdentity(storage, id), isA<IdentityMatches>());
    });

    test('a missing folder is missing, never empty', () async {
      vault.deleteSync(recursive: true);

      expect(await checkVaultIdentity(storage, id), isA<VaultFolderMissing>());
    });

    test('a folder without identity, with another, or with a damaged one '
        'is not the synced vault', () async {
      final IdentityCheck none = await checkVaultIdentity(storage, id);
      expect((none as NotTheSyncedVault).found, isA<IdentityMissing>());

      await writeVaultIdentity(
        storage,
        VaultIdentity(StableVaultId.generate()),
      );
      final IdentityCheck other = await checkVaultIdentity(storage, id);
      expect((other as NotTheSyncedVault).found, isA<IdentityFound>());

      writeBytes(vault.path, '.plumo/vault.json', utf8.encode('{"format":'));
      final IdentityCheck damaged = await checkVaultIdentity(storage, id);
      expect((damaged as NotTheSyncedVault).found, isA<IdentityUnreadable>());
    });
  });
}
