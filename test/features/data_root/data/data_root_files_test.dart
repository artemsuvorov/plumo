import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/core/atomic_file.dart';
import 'package:plumo/features/data_root/data/data_root_files.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';

final RootId _a = RootId('0123456789abcdef0123456789abcdef');
final RootId _b = RootId('fedcba9876543210fedcba9876543210');
final DateTime _t = DateTime.utc(2026, 11, 28, 9, 30);

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('plumo_data_root_');
    file = File(p.join(dir.path, DataRootFileNames.bootstrap));
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Future<RecordRead<Bootstrap>> readBootstrap() =>
      readRecord(file, Bootstrap.fromJson);

  test('a missing file is missing, and reading creates nothing', () async {
    expect(await readBootstrap(), isA<RecordMissing<Bootstrap>>());
    expect(dir.listSync(), isEmpty);
  });

  test('each record round-trips through its file', () async {
    final Bootstrap bootstrap = Bootstrap(
      mode: RootMode.custom,
      customPath:
          r'E:\'
          '\u{1D49C} \u{41F}\u{43B}\u{44E}\u{43C}\u{43E}',
      rootId: _b,
    );
    await writeRecord(file, bootstrap.toJson());
    expect(
      await readBootstrap(),
      isA<RecordFound<Bootstrap>>().having(
        (RecordFound<Bootstrap> r) => r.record,
        'record',
        bootstrap,
      ),
    );

    final File markerFile = File(p.join(dir.path, DataRootFileNames.marker));
    final DataRootMarker marker = DataRootMarker(rootId: _a, createdAt: _t);
    await writeRecord(markerFile, marker.toJson());
    final RecordRead<DataRootMarker> readMarker = await readRecord(
      markerFile,
      DataRootMarker.fromJson,
    );
    expect((readMarker as RecordFound<DataRootMarker>).record, marker);

    final File leaseFile = File(p.join(dir.path, DataRootFileNames.lease));
    final MigrationLease lease = MigrationLease(
      moveId: MoveId.generate(),
      role: LeaseRole.destination,
      otherRootId: _a,
      startedAt: _t,
    );
    await writeRecord(leaseFile, lease.toJson());
    final RecordRead<MigrationLease> readLease = await readRecord(
      leaseFile,
      MigrationLease.fromJson,
    );
    expect((readLease as RecordFound<MigrationLease>).record, lease);
  });

  test('the written file is UTF-8 JSON with a final newline', () async {
    await writeRecord(
      file,
      Bootstrap(
        mode: RootMode.custom,
        customPath: 'D:\u{1D49C}',
        rootId: _a,
      ).toJson(),
    );
    final List<int> bytes = file.readAsBytesSync();
    expect(bytes.take(3), isNot(<int>[0xEF, 0xBB, 0xBF]));
    final String text = utf8.decode(bytes);
    expect(text, endsWith('}\n'));
    expect(text, contains('D:\u{1D49C}'));
  });

  group('a file that cannot be taken as a record is unreadable', () {
    Future<void> expectUnreadable(String why, List<int> bytes) async {
      file.writeAsBytesSync(bytes);
      expect(
        await readBootstrap(),
        isA<RecordUnreadable<Bootstrap>>(),
        reason: why,
      );
      // Never repaired or replaced.
      expect(file.readAsBytesSync(), bytes, reason: why);
    }

    test('empty, torn, not UTF-8, or not JSON', () async {
      final List<int> valid = utf8.encode(
        jsonEncode(Bootstrap(mode: RootMode.standard, rootId: _a).toJson()),
      );
      await expectUnreadable('empty', <int>[]);
      await expectUnreadable('torn', valid.sublist(0, valid.length ~/ 2));
      await expectUnreadable('not UTF-8', <int>[0x7B, 0xFF, 0xFE, 0x7D]);
      await expectUnreadable('not JSON', utf8.encode('root = here'));
      await expectUnreadable('a JSON list', utf8.encode('[]'));
      await expectUnreadable(
        'wrong fields',
        utf8.encode('{"version": 1, "mode": "default"}'),
      );
    });

    test('a folder where the file should be, never "missing"', () async {
      Directory(file.path).createSync();
      expect(await readBootstrap(), isA<RecordUnreadable<Bootstrap>>());
      expect(Directory(file.path).existsSync(), isTrue);
    });
  });

  test(
    'a byte-order mark from an editor such as Notepad is accepted',
    () async {
      final Bootstrap bootstrap = Bootstrap(
        mode: RootMode.standard,
        rootId: _a,
      );
      file.writeAsBytesSync(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(jsonEncode(bootstrap.toJson())),
      ]);
      expect(
        (await readBootstrap() as RecordFound<Bootstrap>).record,
        bootstrap,
      );
    },
  );

  test('a record from a newer Plumo is reported with its version', () async {
    file.writeAsStringSync('{"version": 5, "anything": "new"}');
    expect(
      await readBootstrap(),
      isA<RecordFromNewerVersion<Bootstrap>>().having(
        (RecordFromNewerVersion<Bootstrap> r) => r.version,
        'version',
        5,
      ),
    );
    expect(file.readAsStringSync(), '{"version": 5, "anything": "new"}');
  });

  test('reading leaves the file exactly as it was', () async {
    await writeRecord(
      file,
      Bootstrap(mode: RootMode.standard, rootId: _a).toJson(),
    );
    final List<int> before = file.readAsBytesSync();
    final DateTime modified = file.lastModifiedSync();
    await readBootstrap();
    expect(file.readAsBytesSync(), before);
    expect(file.lastModifiedSync(), modified);
  });

  group('writing', () {
    test('keeps the previous record when the flush fails', () async {
      final Bootstrap old = Bootstrap(mode: RootMode.standard, rootId: _a);
      await writeRecord(file, old.toJson());
      await expectLater(
        writeRecord(
          file,
          Bootstrap(mode: RootMode.standard, rootId: _b).toJson(),
          flush: (RandomAccessFile f) =>
              throw const FileSystemException('disk full'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect((await readBootstrap() as RecordFound<Bootstrap>).record, old);
      expect(
        dir.listSync().map((FileSystemEntity e) => p.basename(e.path)),
        <String>[DataRootFileNames.bootstrap],
        reason: 'no temporary file left behind',
      );
      expect(
        dir.listSync().any(
          (FileSystemEntity e) => e.path.endsWith(atomicWriteTempSuffix),
        ),
        isFalse,
      );
    });

    test('never creates the folder', () async {
      final File inMissing = File(p.join(dir.path, 'absent', 'bootstrap.json'));
      await expectLater(
        writeRecord(
          inMissing,
          Bootstrap(mode: RootMode.standard, rootId: _a).toJson(),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(Directory(p.join(dir.path, 'absent')).existsSync(), isFalse);
    });

    test('syncs the folder after the rename, where there is a sync', () async {
      final List<String> synced = <String>[];
      await writeRecord(
        file,
        Bootstrap(mode: RootMode.standard, rootId: _a).toJson(),
        syncDirectory: (Directory d) async {
          // The new record is in place before its folder is synced.
          expect(file.existsSync(), isTrue);
          synced.add(d.path);
        },
      );
      expect(synced, <String>[dir.path]);
    });
  });
}
