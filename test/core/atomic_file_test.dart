import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/core/atomic_file.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('plumo_atomic'));
  tearDown(() => dir.deleteSync(recursive: true));

  File target() => File(p.join(dir.path, 'j.json'));

  List<String> names() => <String>[
    for (final FileSystemEntity e in dir.listSync()) p.basename(e.path),
  ]..sort();

  test('writes the bytes and leaves nothing else', () async {
    await writeFileAtomically(target(), <int>[1, 2, 3]);
    expect(target().readAsBytesSync(), <int>[1, 2, 3]);
    expect(names(), <String>['j.json']);
  });

  test('flushes the data before the file is published', () async {
    target().writeAsBytesSync(<int>[9]);
    final List<String> seen = <String>[];
    await writeFileAtomically(
      target(),
      <int>[1, 2, 3],
      flush: (RandomAccessFile file) async {
        // At flush time the new data is complete in the temporary file and
        // the target still has its old content.
        seen.add('flush ${await file.length()} bytes');
        expect(target().readAsBytesSync(), <int>[9]);
        await file.flush();
      },
    );
    expect(seen, <String>['flush 3 bytes']);
    expect(target().readAsBytesSync(), <int>[1, 2, 3]);
  });

  test(
    'a failed flush publishes nothing and removes the temporary file',
    () async {
      target().writeAsBytesSync(<int>[9]);
      await expectLater(
        writeFileAtomically(
          target(),
          <int>[1, 2, 3],
          flush: (RandomAccessFile file) =>
              throw const FileSystemException('flush failed'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(target().readAsBytesSync(), <int>[9], reason: 'old content kept');
      expect(names(), <String>['j.json']);
    },
  );

  test('a failed flush of a new file leaves no file at all', () async {
    await expectLater(
      writeFileAtomically(
        target(),
        <int>[1],
        flush: (RandomAccessFile file) =>
            throw const FileSystemException('flush failed'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(names(), isEmpty);
  });
}
