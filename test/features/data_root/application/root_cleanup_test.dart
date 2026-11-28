import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/application/root_cleanup.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';

void main() {
  late Directory folder;

  setUp(() => folder = Directory.systemTemp.createTempSync('plumo_temps_'));
  tearDown(() => folder.deleteSync(recursive: true));

  List<String> names() =>
      folder.listSync().map((FileSystemEntity e) => p.basename(e.path)).toList()
        ..sort();

  test("removes only a record's own leftover temporary files", () async {
    for (final String name in <String>[
      'migration.json.3b3cd7f1.plumo-tmp',
      'migration.json.0.plumo-tmp',
      'migration.json',
      'migration.json.bak',
      'migration.json.zz.plumo-tmp',
      'settings.json.3b3cd7f1.plumo-tmp',
      'xmigration.json.3b3cd7f1.plumo-tmp',
    ]) {
      File(p.join(folder.path, name)).writeAsStringSync('x');
    }
    Directory(p.join(folder.path, 'migration.json.1.plumo-tmp')).createSync();
    expect(
      await removeRecordTemps(folder.path, DataRootFileNames.lease),
      isTrue,
    );
    expect(names(), <String>[
      'migration.json',
      'migration.json.1.plumo-tmp',
      'migration.json.bak',
      'migration.json.zz.plumo-tmp',
      'settings.json.3b3cd7f1.plumo-tmp',
      'xmigration.json.3b3cd7f1.plumo-tmp',
    ]);
  });

  test('a folder that is not there has nothing left', () async {
    expect(
      await removeRecordTemps(
        p.join(folder.path, 'gone'),
        DataRootFileNames.lease,
      ),
      isFalse,
    );
  });
}
