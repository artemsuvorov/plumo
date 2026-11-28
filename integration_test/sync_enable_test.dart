import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

import '../test/features/sync/support/sync_fixture.dart';

/// Binding vaults on the real platform (M6, slice 4): on Android, the
/// vaults, the Git directories, and the bare remote are all in
/// app-private storage. A local remote opens no network connection, so
/// this runs with the other integration tests.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a first upload and a first download, byte for byte', (_) async {
    final Directory tmp = await getApplicationSupportDirectory();
    final Directory root = tmp.createTempSync('plumo_enable_');
    addTearDown(() => root.deleteSync(recursive: true));
    final SyncFixture fixture = SyncFixture(root.path);

    final SyncDevice a = fixture.device('a');
    final Map<String, List<int>> notes = <String, List<int>>{
      'Plan.md': '# Plan\r\nWith CRLF\r\n'.codeUnits,
      'Ideas/Note.md': 'LF only\n'.codeUnits,
      'Bom.md': <int>[0xEF, 0xBB, 0xBF, 0x78],
    };
    notes.forEach((String path, List<int> bytes) {
      final File f = File(p.join(a.folder, path));
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(bytes);
    });

    final EnableOutcome up = await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    );
    expect(up, isA<SyncEnabled>());
    expect((up as SyncEnabled).push, isA<PushSucceeded>());

    final SyncDevice b = fixture.device('b');
    final EnableOutcome down = await b.enabler.enableWithDownload(
      vault: b.vault,
      storage: b.storage,
      vaultId: up.binding.vaultId,
      remoteUrl: fixture.remote,
    );
    expect(down, isA<SyncEnabled>());
    notes.forEach((String path, List<int> bytes) {
      expect(
        File(p.join(b.folder, path)).readAsBytesSync(),
        bytes,
        reason: path,
      );
    });
    expect(
      File(p.join(b.folder, '.plumo', 'vault.json')).readAsBytesSync(),
      File(p.join(a.folder, '.plumo', 'vault.json')).readAsBytesSync(),
    );
  });
}
