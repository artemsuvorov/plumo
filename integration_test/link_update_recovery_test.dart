import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/link_updater.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import 'support/app_driver.dart';

/// M4 slice 7 on the real platform: a link update interrupted on real
/// files is found after a restart, finished, undone, and dismissed from
/// the notice, and every byte outside the link targets stays.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('link_update');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('an interrupted link update is finished, undone, and '
      'dismissed after a restart', (tester) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Library');

    // Written as files, with a byte-order mark and CRLF in one of them.
    final Map<String, (List<int>, List<int>)> notes =
        <String, (List<int>, List<int>)>{
          'A.md': (
            utf8.encode('See [[Plan]] first.\n'),
            utf8.encode('See [[Roadmap]] first.\n'),
          ),
          'B.md': (
            <int>[
              0xEF,
              0xBB,
              0xBF,
              ...utf8.encode('[[Plan|p]]  \r\n`[[Plan]]`\r\n'),
            ],
            <int>[
              0xEF,
              0xBB,
              0xBF,
              ...utf8.encode('[[Roadmap|p]]  \r\n`[[Plan]]`\r\n'),
            ],
          ),
        };
    notes.forEach((String name, (List<int>, List<int>) bytes) {
      app.noteFile('Library/$name').writeAsBytesSync(bytes.$1);
    });
    app.noteFile('Library/Plan.md').writeAsStringSync('# Plan\n');

    // An update stopped after A.md was written, as by a crash.
    final Vault vault = (await JsonVaultRegistry(
      File(p.join(support.path, 'vault_registry.json')),
    ).load()).single;
    final LinkUpdater crashing = LinkUpdater(
      storage: SerializedVaultStorage(
        LocalVaultStorage(p.join(documents.path, 'Plumo', 'Library')),
      ),
      journals: app.linkJournals,
      vault: vault.id.value,
      checkpoint: (String step) async {
        if (step == 'note:B.md') {
          throw StateError('crash');
        }
      },
    );
    final LinkUpdatePlan plan = await crashing.plan(
      description: 'Rename Plan to Roadmap',
      notes: <VaultPath>[VaultPath.parse('A.md'), VaultPath.parse('B.md')],
      newTargetOf: (VaultPath n, LocatedWikiLink l) =>
          l.parts.target == 'Plan' ? 'Roadmap' : null,
    );
    await expectLater(crashing.apply(plan), throwsStateError);

    Uint8List bytesOf(String name) =>
        app.noteFile('Library/$name').readAsBytesSync();
    expect(bytesOf('A.md'), notes['A.md']!.$2);
    expect(bytesOf('B.md'), notes['B.md']!.$1);

    // After a restart the vault opens with the notice.
    await app.start();
    await app.pumpUntilFound(
      find.textContaining('A link update was interrupted'),
    );
    await app.tapWhenShown(find.text('Review'));
    await app.pumpUntilFound(find.text('Rename Plan to Roadmap'));
    await app.tapWhenShown(find.text('Finish'));
    await app.pumpUntilFound(find.text('Links updated'));
    expect(bytesOf('A.md'), notes['A.md']!.$2);
    expect(bytesOf('B.md'), notes['B.md']!.$2);
    await app.tapWhenShown(find.text('Close'));

    await app.pumpUntilFound(find.text('A link update can still be undone.'));
    await app.tapWhenShown(find.text('Review'));
    await app.tapWhenShown(find.text('Undo'));
    await app.pumpUntilFound(find.text('Link update undone'));
    expect(bytesOf('A.md'), notes['A.md']!.$1);
    expect(bytesOf('B.md'), notes['B.md']!.$1);
    await app.tapWhenShown(find.text('Close'));

    await app.tapWhenShown(find.text('Review'));
    await app.tapWhenShown(find.text('Dismiss'));
    await app.pumpUntilGone(find.text('Review'));
    expect(app.linkJournals.hasAny(vault.id.value), isFalse);
  });
}
