import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/data/file_failures.dart';
import 'package:plumo/features/data_root/data/root_copier.dart';
import 'package:plumo/features/data_root/data/root_manifest_reader.dart';
import 'package:plumo/features/data_root/domain/root_manifest.dart';

void main() {
  late Directory source;
  late Directory destination;

  setUp(() {
    source = Directory.systemTemp.createTempSync('plumo_copy_src_');
    destination = Directory.systemTemp.createTempSync('plumo_copy_dst_');
  });
  tearDown(() {
    source.deleteSync(recursive: true);
    destination.deleteSync(recursive: true);
  });

  void write(Directory root, String relative, List<int> bytes) {
    File(p.joinAll(<String>[root.path, ...relative.split('/')]))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
  }

  Future<RootManifest> seed() async {
    write(source, 'vaults/registry.json', '{"version": 1}'.codeUnits);
    write(
      source,
      'indexes/v/index.sqlite',
      List<int>.generate((2 << 20) + 17, (int i) => i * 31 & 255),
    );
    write(source, 'workspace/ж.json', <int>[0xEF, 0xBB, 0xBF, 0x0D, 0x0A]);
    write(source, 'empty.bin', <int>[]);
    Directory(p.join(source.path, 'links', 'journals'))
        .createSync(recursive: true);
    return readRootManifest(source.path);
  }

  test('copies every folder and file byte for byte', () async {
    final RootManifest manifest = await seed();
    final RootCopier copier = RootCopier(
      source: source.path,
      destination: destination.path,
      manifest: manifest,
    );
    await copier.copy();
    expect(
      manifest.differencesFrom(await readRootManifest(destination.path)),
      isEmpty,
    );
    expect(
      copier.created,
      hasLength(manifest.folders.length + manifest.files.length),
    );
  });

  test('never overwrites: an entry in the way stops the copy', () async {
    final RootManifest manifest = await seed();
    write(destination, 'vaults/registry.json', 'mine'.codeUnits);
    final RootCopier copier = RootCopier(
      source: source.path,
      destination: destination.path,
      manifest: manifest,
    );
    await expectLater(
      copier.copy(),
      throwsA(isA<CopyConflict>().having((c) => c.path, 'path', 'vaults')),
    );
    expect(await copier.removeCreated(), isEmpty);
    expect(
      File(p.join(destination.path, 'vaults', 'registry.json'))
          .readAsStringSync(),
      'mine',
    );
  });

  test('a file that appears meanwhile is not overwritten', () async {
    final RootManifest manifest = await seed();
    final RootCopier copier = RootCopier(
      source: source.path,
      destination: destination.path,
      manifest: manifest,
      hook: (String step) async {
        if (step == 'file:vaults/registry.json') {
          write(destination, 'vaults/registry.json', 'theirs'.codeUnits);
        }
      },
    );
    await expectLater(copier.copy(), throwsA(isA<CopyConflict>()));
    final List<String> left = await copier.removeCreated();
    expect(left, contains('vaults'), reason: 'not empty, so kept');
    expect(
      File(p.join(destination.path, 'vaults', 'registry.json'))
          .readAsStringSync(),
      'theirs',
    );
  });

  test('a source file changed while it is copied is caught', () async {
    final RootManifest manifest = await seed();
    bool changed = false;
    final RootCopier copier = RootCopier(
      source: source.path,
      destination: destination.path,
      manifest: manifest,
      hook: (String step) async {
        if (step == 'chunk:indexes/v/index.sqlite' && !changed) {
          changed = true;
          final RandomAccessFile f = File(
            p.join(source.path, 'indexes', 'v', 'index.sqlite'),
          ).openSync(mode: FileMode.append);
          f.writeFromSync(<int>[1, 2, 3]);
          f.closeSync();
        }
      },
    );
    await expectLater(
      copier.copy(),
      throwsA(
        isA<CopySourceChanged>().having(
          (c) => c.path,
          'path',
          'indexes/v/index.sqlite',
        ),
      ),
    );
  });

  test(
    'a failure mid-file is classified, and everything created is removed',
    () async {
      final RootManifest manifest = await seed();
      final RootCopier copier = RootCopier(
        source: source.path,
        destination: destination.path,
        manifest: manifest,
        hook: (String step) async {
          if (step == 'chunk:indexes/v/index.sqlite') {
            throw const FileSystemException(
              'write failed',
              'index.sqlite',
              OSError('There is not enough space on the disk.', 112),
            );
          }
        },
      );
      await expectLater(
        copier.copy(),
        throwsA(
          isA<CopyEntryFailed>()
              .having((c) => c.path, 'path', 'indexes/v/index.sqlite')
              .having((c) => c.kind, 'kind', FileFailureKind.diskFull),
        ),
      );
      expect(
        File(p.join(destination.path, 'indexes', 'v', 'index.sqlite'))
            .lengthSync(),
        lessThan(manifest.files['indexes/v/index.sqlite']!.size),
        reason: 'a partial file was written',
      );
      expect(await copier.removeCreated(), isEmpty);
      expect(destination.listSync(), isEmpty);
    },
    skip: Platform.isWindows ? false : 'Windows error code',
  );

  test(
    'a source file locked by another handle is reported as locked',
    () async {
      final RootManifest manifest = await seed();
      final RandomAccessFile holder = File(
        p.join(source.path, 'vaults', 'registry.json'),
      ).openSync(mode: FileMode.append);
      holder.lockSync(FileLock.exclusive);
      final RootCopier copier = RootCopier(
        source: source.path,
        destination: destination.path,
        manifest: manifest,
      );
      try {
        await expectLater(
          copier.copy(),
          throwsA(
            isA<CopyEntryFailed>().having(
              (c) => c.kind,
              'kind',
              FileFailureKind.locked,
            ),
          ),
        );
      } finally {
        holder.closeSync();
      }
      expect(await copier.removeCreated(), isEmpty);
      expect(destination.listSync(), isEmpty);
    },
    skip: Platform.isWindows ? false : 'POSIX locks are advisory',
  );
}
