import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/application/link_update_journals.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/data/local_vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

/// Removing a vault with link-update journals, composed as main.dart does:
/// the journals block removal while active, quarantined records never do,
/// and removal never deletes either.
void main() {
  late Directory temp;
  late Directory linkUpdates;
  late VaultService vaults;
  late Vault vault;
  late List<VaultId> forgotten;

  FileLinkUpdateJournals journals({Future<void> Function(File)? deleteFile}) =>
      FileLinkUpdateJournals(linkUpdates, deleteFile: deleteFile);

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('plumo_removal');
    linkUpdates = Directory(p.join(temp.path, 'support', 'link_updates'));
    forgotten = <VaultId>[];
    final FileLinkUpdateJournals guard = journals();
    vaults = VaultService(
      registry: JsonVaultRegistry(
        File(p.join(temp.path, 'support', 'vault_registry.json')),
      ),
      locations: LocalVaultLocations(p.join(temp.path, 'documents', 'Plumo')),
      removalBlocker: (VaultId id) async => guard.removalBlockReason(id.value),
      // As main.dart: the index and layout, never the journals.
      forgetAppData: (VaultId id) async => forgotten.add(id),
    );
    vault = await vaults.createVault('Personal');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  File active(String id) =>
      File(p.join(linkUpdates.path, vault.id.value, '$id.json'));

  Future<void> expectRemovalRefused() async {
    await expectLater(
      vaults.removeVault(vault.id),
      throwsA(
        isA<VaultActionRejected>().having(
          (VaultActionRejected r) => r.message,
          'message',
          contains('link update that is not dismissed'),
        ),
      ),
    );
    expect(await vaults.listVaults(), hasLength(1));
    expect(forgotten, isEmpty);
  }

  test('an active readable journal blocks removal until dismissed', () async {
    final Uint8List original = Uint8List.fromList(utf8.encode('[[A]]'));
    const List<TargetEdit> edits = <TargetEdit>[
      TargetEdit(start: 2, end: 3, oldTarget: 'A', newTarget: 'B'),
    ];
    await journals().save(
      LinkUpdateJournal(
        id: 'u1',
        vault: vault.id.value,
        created: DateTime.utc(2026, 11, 21),
        description: 'Rename A to B',
        status: JournalStatus.applied,
        entries: <JournalEntry>[
          JournalEntry(
            path: VaultPath.parse('n.md'),
            original: original,
            edits: edits,
            updatedHash: hashOf(updatedBytesOf(original, edits)),
          ),
        ],
      ),
    );
    await expectRemovalRefused();

    await journals().delete(vault.id.value, 'u1');
    await vaults.removeVault(vault.id);
    expect(await vaults.listVaults(), isEmpty);
  });

  test('an unreadable record blocks removal, also when moving it aside '
      'fails; once moved aside, removal keeps it', () async {
    final List<int> bytes = <int>[0x00, 0xFF, 0x7B];
    active('u9')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    await expectRemovalRefused();

    await expectLater(
      journals(
        deleteFile: (File f) => throw FileSystemException('in use', f.path),
      ).quarantine(vault.id.value, 'u9'),
      throwsA(isA<JournalWriteFailed>()),
    );
    await expectRemovalRefused();

    final String keptAt = await journals().quarantine(vault.id.value, 'u9');
    await vaults.removeVault(vault.id);

    expect(await vaults.listVaults(), isEmpty);
    expect(forgotten, <VaultId>[vault.id]);
    // Both copies, the one left by the failed attempt and this one, stay.
    final Directory quarantine = Directory(p.dirname(keptAt));
    expect(quarantine.listSync(), hasLength(2));
    for (final FileSystemEntity e in quarantine.listSync()) {
      expect((e as File).readAsBytesSync(), bytes);
    }
  });
}
