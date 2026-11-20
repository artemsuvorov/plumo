import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/core/directory_sync.dart';
import 'package:plumo/features/links/application/link_update_journals.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';

/// ADR-013, section 10, on the real platform: Android syncs the journal's
/// folder with fsync; Windows uses no directory sync at all.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the platform directory sync', (tester) async {
    final DirectorySync? sync = platformDirectorySync();
    if (!Platform.isAndroid) {
      expect(sync, isNull, reason: 'scoped to crashes, not power loss');
      return;
    }
    expect(sync, isNotNull);
    final Directory support = await getApplicationSupportDirectory();
    final Directory dir = Directory(p.join(support.path, 'sync_probe'))
      ..createSync(recursive: true);
    addTearDown(() => dir.deleteSync(recursive: true));

    // A real folder in app storage: fsync succeeds.
    File(p.join(dir.path, 'a.json')).writeAsStringSync('{}', flush: true);
    await sync!(dir);

    // A folder that is gone: the failure is reported, not ignored.
    await expectLater(
      sync(Directory(p.join(dir.path, 'missing'))),
      throwsA(isA<FileSystemException>()),
    );

    // The journal store syncs on every publish, through new folders too.
    final FileLinkUpdateJournals journals = FileLinkUpdateJournals(
      Directory(p.join(dir.path, 'link_updates')),
      syncDirectory: sync,
    );
    await journals.save(
      LinkUpdateJournal(
        id: 'u1',
        vault: 'v',
        created: DateTime.utc(2026, 11, 21),
        description: 'probe',
        status: JournalStatus.applied,
        entries: const <JournalEntry>[],
      ),
    );
    expect((await journals.list('v')).single, isA<ReadableJournal>());

    // Moving an unreadable record aside syncs too, and keeps its bytes.
    final File damaged = File(p.join(dir.path, 'link_updates', 'v', 'x.json'))
      ..writeAsBytesSync(<int>[0xFF]);
    final String keptAt = await journals.quarantine('v', 'x');
    expect(File(keptAt).readAsBytesSync(), <int>[0xFF]);
    expect(damaged.existsSync(), isFalse);
    expect((await journals.list('v')).single.id, 'u1');
  });
}
