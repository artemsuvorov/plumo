import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/data/file_failures.dart';
import 'package:plumo/features/data_root/data/root_manifest_reader.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/root_manifest.dart';

/// SHA-256 of "abc" (FIPS 180-2, appendix B.1).
const String _abc =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

/// SHA-256 of no bytes.
const String _empty =
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('plumo_manifest_'));
  tearDown(() {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  File write(String relative, String text) {
    final File file =
        File(p.joinAll(<String>[root.path, ...relative.split('/')]))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(text);
    return file;
  }

  test('lists every folder and file with its size and SHA-256', () async {
    write('vaults/registry.json', 'abc');
    write('indexes/v1/index.sqlite', '');
    Directory(p.join(root.path, 'workspace')).createSync();
    final RootManifest manifest = await readRootManifest(root.path);
    expect(manifest.folders, <String>{
      'vaults',
      'indexes',
      'indexes/v1',
      'workspace',
    });
    expect(manifest.files, <String, ManifestFile>{
      'vaults/registry.json': const ManifestFile(size: 3, sha256: _abc),
      'indexes/v1/index.sqlite': const ManifestFile(size: 0, sha256: _empty),
    });
    expect(manifest.totalBytes, 3);
    expect(manifest.longestPath, 'indexes/v1/index.sqlite'.length);
  });

  test('leaves out the root records at the top only', () async {
    for (final String name in rootRecordNames) {
      write(name, 'record');
      write('settings/$name', 'not a record here');
    }
    final RootManifest manifest = await readRootManifest(root.path);
    expect(
      manifest.files.keys,
      unorderedEquals(<String>[
        for (final String name in rootRecordNames) 'settings/$name',
      ]),
    );
  });

  test('hashes large files in chunks, byte for byte', () async {
    final File file = File(p.join(root.path, 'big.bin'));
    final List<int> bytes = List<int>.generate(3 << 20, (int i) => i * 7 & 255);
    file.writeAsBytesSync(bytes);
    final ManifestFile hashed = await hashFile(file, 'big.bin');
    expect(hashed.size, bytes.length);
    bytes[bytes.length - 1] ^= 1;
    file.writeAsBytesSync(bytes);
    final ManifestFile changed = await hashFile(file, 'big.bin');
    expect(changed.size, hashed.size);
    expect(changed.sha256, isNot(hashed.sha256));
  });

  test('a junction or link refuses the root, and is not followed', () async {
    final Directory outside = Directory.systemTemp.createTempSync('plumo_out_');
    addTearDown(() => outside.deleteSync(recursive: true));
    File(p.join(outside.path, 'secret.txt')).writeAsStringSync('outside');
    write('workspace/a.json', '{}');
    // A junction on Windows, a symbolic link elsewhere.
    Link(p.join(root.path, 'workspace', 'away')).createSync(outside.path);
    await expectLater(
      readRootManifest(root.path),
      throwsA(
        isA<ManifestHasLink>().having((e) => e.path, 'path', 'workspace/away'),
      ),
    );
  });

  test('a root that is itself a link is refused', () async {
    final String link = '${root.path}-link';
    Link(link).createSync(root.path);
    addTearDown(() => Link(link).deleteSync());
    await expectLater(readRootManifest(link), throwsA(isA<ManifestHasLink>()));
  });

  test('a missing root is unreadable', () async {
    await expectLater(
      readRootManifest(p.join(root.path, 'nothing')),
      throwsA(
        isA<ManifestUnreadable>().having(
          (e) => e.kind,
          'kind',
          FileFailureKind.missing,
        ),
      ),
    );
  });

  test('a file another handle has locked is reported as locked', () async {
    final File file = write('indexes/v1/index.sqlite', 'data');
    final RandomAccessFile holder = file.openSync(mode: FileMode.append);
    addTearDown(holder.closeSync);
    holder.lockSync(FileLock.exclusive);
    await expectLater(
      readRootManifest(root.path),
      throwsA(
        isA<ManifestUnreadable>()
            .having((e) => e.path, 'path', 'indexes/v1/index.sqlite')
            .having((e) => e.kind, 'kind', FileFailureKind.locked),
      ),
    );
  }, skip: Platform.isWindows ? false : 'POSIX locks are advisory');

  group('mapped', () {
    const ManifestFile f = ManifestFile(size: 1, sha256: 'x');

    test('moves paths and adds the folders they need', () {
      final RootManifest legacy = RootManifest(
        files: <String, ManifestFile>{
          'vault_registry.json': f,
          'link_updates/v/j.json': f,
          'other.txt': f,
        },
        folders: <String>{'link_updates', 'link_updates/v', 'workspace'},
      );
      final RootManifest moved = legacy.mapped(legacyToDataRoot);
      expect(moved.files.keys.toSet(), <String>{
        'vaults/registry.json',
        'links/journals/v/j.json',
        'other.txt',
      });
      expect(moved.folders, <String>{
        'vaults',
        'links',
        'links/journals',
        'links/journals/v',
        'workspace',
      });
    });

    test('refuses two entries on one path, or a file on a folder', () {
      expect(
        () => RootManifest(
          files: <String, ManifestFile>{'a': f, 'b': f},
          folders: <String>{},
        ).mapped((String _) => 'c'),
        throwsArgumentError,
      );
      expect(
        () => RootManifest(
          files: <String, ManifestFile>{'vaults': f, 'vault_registry.json': f},
          folders: <String>{},
        ).mapped(legacyToDataRoot),
        throwsArgumentError,
      );
    });

    test('the legacy mapping covers every area and nothing else', () {
      for (int i = 0; i < AreaLayout.legacy.allPaths.length; i++) {
        expect(
          legacyToDataRoot(AreaLayout.legacy.allPaths[i]),
          AreaLayout.dataRoot.allPaths[i],
        );
      }
      expect(legacyToDataRoot('link_updatesX/a'), 'link_updatesX/a');
      expect(legacyToDataRoot('settings.json.bak'), 'settings.json.bak');
    });
  });

  group('differences', () {
    RootManifest manifest(Map<String, String> files, Set<String> folders) =>
        RootManifest(
          files: <String, ManifestFile>{
            for (final MapEntry<String, String> e in files.entries)
              e.key: ManifestFile(size: e.value.length, sha256: e.value),
          },
          folders: folders,
        );

    test('none between equal manifests', () {
      final RootManifest a = manifest(
        <String, String>{'f': 'x'},
        <String>{'d'},
      );
      expect(
        a.differencesFrom(manifest(<String, String>{'f': 'x'}, <String>{'d'})),
        isEmpty,
      );
    });

    test('names every missing, added, and changed entry', () {
      final RootManifest before = manifest(
        <String, String>{'a': 'x', 'b': 'y'},
        <String>{'d', 'e'},
      );
      final RootManifest after = manifest(
        <String, String>{'a': 'z', 'c': 'y'},
        <String>{'d', 'f'},
      );
      expect(before.differencesFrom(after), <String>[
        'file a differs: 1 bytes, x became 1 bytes, z',
        'file b is missing',
        'file c was added',
        'folder e is missing',
        'folder f was added',
      ]);
    });

    test('a name differing only in case is a difference', () {
      expect(
        manifest(<String, String>{'A.json': 'x'}, <String>{}).differencesFrom(
          manifest(<String, String>{'a.json': 'x'}, <String>{}),
        ),
        hasLength(2),
      );
    });
  });

  group('failure kinds', () {
    FileFailureKind kind(int code) =>
        classifyFileFailure(FileSystemException('x', 'p', OSError('m', code)));

    test('from Windows error codes', () {
      expect(kind(112), FileFailureKind.diskFull);
      expect(kind(39), FileFailureKind.diskFull);
      expect(kind(5), FileFailureKind.permissionDenied);
      expect(kind(19), FileFailureKind.permissionDenied);
      expect(kind(32), FileFailureKind.locked);
      expect(kind(33), FileFailureKind.locked);
      expect(kind(206), FileFailureKind.pathTooLong);
      expect(kind(3), FileFailureKind.missing);
      expect(kind(21), FileFailureKind.missing);
      expect(kind(87), FileFailureKind.other);
    }, skip: Platform.isWindows ? false : 'Windows codes');

    test('from POSIX error codes', () {
      expect(kind(28), FileFailureKind.diskFull);
      expect(kind(13), FileFailureKind.permissionDenied);
      expect(kind(30), FileFailureKind.permissionDenied);
      expect(kind(36), FileFailureKind.pathTooLong);
      expect(kind(2), FileFailureKind.missing);
    }, skip: Platform.isWindows ? 'POSIX codes' : false);

    test('without an OS error', () {
      expect(
        classifyFileFailure(const FileSystemException('x')),
        FileFailureKind.other,
      );
    });
  });
}
