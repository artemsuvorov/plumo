// The Windows data root: Windows paths, known folders, and drive
// letters, which exist only there. Android has its own tests
// (data_root_android_test.dart), which run everywhere.
@TestOn('windows')
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/application/destination_check.dart';
import 'package:plumo/features/data_root/data/file_failures.dart';
import 'package:plumo/features/data_root/data/win32_volume_inspector.dart';
import 'package:plumo/features/data_root/domain/root_manifest.dart';
import 'package:plumo/features/data_root/domain/volume_facts.dart';

final class _Volumes implements VolumeInspector {
  _Volumes(this.facts);

  VolumeFacts facts;
  final List<String> asked = <String>[];

  @override
  Future<VolumeFacts> inspect(String folder) async {
    asked.add(folder);
    return facts;
  }
}

const VolumeFacts _ntfs = VolumeFacts(
  kind: DriveKind.fixed,
  fileSystem: 'NTFS',
  freeBytes: 1 << 40,
);

RootManifest _manifest({int bytes = 1000, String longest = 'a/b.json'}) =>
    RootManifest(
      files: <String, ManifestFile>{
        longest: ManifestFile(size: bytes, sha256: '0' * 64),
      },
      folders: <String>{},
    );

/// Every entry under [root], to show nothing was created.
List<String> _tree(Directory root) =>
    root.listSync(recursive: true).map((e) => e.path).toList()..sort();

/// A drive letter that is not in use, or null.
String? _missingDrive() {
  for (final String letter in 'QRSTUVWXYZ'.split('')) {
    if (!Directory('$letter:\\').existsSync()) {
      return letter;
    }
  }
  return null;
}

void main() {
  late Directory base;
  late DestinationRules rules;
  late _Volumes volumes;

  String at(String relative) =>
      p.joinAll(<String>[base.path, ...relative.split('/')]);

  setUp(() {
    // Resolved, so the paths compare as Windows reports them.
    base = Directory(
      Directory.systemTemp
          .createTempSync('plumo_dest_')
          .resolveSymbolicLinksSync(),
    );
    for (final String folder in <String>[
      'source',
      'vaults/garden',
      'program',
      'local/Plumo',
      'elsewhere',
    ]) {
      Directory(at(folder)).createSync(recursive: true);
    }
    rules = DestinationRules(
      source: at('source'),
      bootstrapFolder: at('local/Plumo'),
      programFolder: at('program'),
      defaultRoot: at('local/Plumo/Data'),
      vaultFolders: <String>[at('vaults/garden')],
    );
    volumes = _Volumes(_ntfs);
  });
  tearDown(() => base.deleteSync(recursive: true));

  Future<DestinationCheck> check(
    String destination, {
    RootManifest? manifest,
  }) => checkDestination(
    destination,
    rules: rules,
    manifest: manifest ?? _manifest(),
    volumes: volumes,
  );

  Matcher refused(DestinationProblem problem) =>
      isA<DestinationRefused>().having((r) => r.problem, 'problem', problem);

  group('accepted', () {
    test('a new folder, without creating it', () async {
      final List<String> before = _tree(base);
      final DestinationCheck result = await check(at('elsewhere/Data'));
      expect(result, isA<DestinationAccepted>());
      expect((result as DestinationAccepted).exists, isFalse);
      expect(result.warnings, isEmpty);
      expect(_tree(base), before, reason: 'checks only read');
      expect(volumes.asked, <String>[at('elsewhere')]);
    });

    test('an existing empty folder', () async {
      final DestinationCheck result = await check(at('elsewhere'));
      expect((result as DestinationAccepted).exists, isTrue);
    });

    test(
      'a folder holding only an empty lock file from a given-up move',
      () async {
        File(at('elsewhere/plumo.lock')).writeAsBytesSync(<int>[]);
        expect(await check(at('elsewhere')), isA<DestinationAccepted>());
      },
    );

    test('the default data folder inside the bootstrap folder', () async {
      expect(await check(at('local/Plumo/Data')), isA<DestinationAccepted>());
    });

    test('a removable or FAT drive, with warnings', () async {
      volumes.facts = const VolumeFacts(
        kind: DriveKind.removable,
        fileSystem: 'exFAT',
        freeBytes: 1 << 40,
      );
      final DestinationCheck result = await check(at('elsewhere/Data'));
      expect((result as DestinationAccepted).warnings, <DestinationWarning>{
        DestinationWarning.removableDrive,
        DestinationWarning.fatFileSystem,
      });
    });
  });

  group('refused', () {
    test('a UNC path', () async {
      expect(
        await check(r'\\server\share\Plumo'),
        refused(DestinationProblem.networkShare),
      );
    });

    test('a mapped network drive', () async {
      volumes.facts = const VolumeFacts(
        kind: DriveKind.network,
        fileSystem: 'NTFS',
        freeBytes: 1 << 40,
      );
      expect(
        await check(at('elsewhere/Data')),
        refused(DestinationProblem.networkShare),
      );
    });

    test('an optical or unknown drive', () async {
      for (final DriveKind kind in <DriveKind>[
        DriveKind.optical,
        DriveKind.unknown,
      ]) {
        volumes.facts = VolumeFacts(
          kind: kind,
          fileSystem: null,
          freeBytes: 1 << 40,
        );
        expect(
          await check(at('elsewhere/Data')),
          refused(DestinationProblem.notALocalDrive),
        );
      }
    });

    test('a relative path', () async {
      expect(
        await check(r'Plumo\Data'),
        refused(DestinationProblem.notALocalPath),
      );
    });

    test('a drive that is not there', () async {
      final String? letter = _missingDrive();
      if (letter == null) {
        markTestSkipped('every drive letter is in use');
        return;
      }
      expect(
        await check('$letter:\\Plumo'),
        refused(DestinationProblem.driveMissing),
      );
    });

    test('a drive root', () async {
      expect(
        await check(p.rootPrefix(base.path)),
        refused(DestinationProblem.notEmpty),
      );
    });

    test('a folder whose parent is missing', () async {
      expect(
        await check(at('nothing/Data')),
        refused(DestinationProblem.parentMissing),
      );
      expect(Directory(at('nothing')).existsSync(), isFalse);
    });

    test('a file in its place', () async {
      File(at('elsewhere/file')).writeAsStringSync('x');
      expect(
        await check(at('elsewhere/file')),
        refused(DestinationProblem.notAFolder),
      );
    });

    test('a junction', () async {
      Link(at('junction')).createSync(at('elsewhere'));
      expect(await check(at('junction')), refused(DestinationProblem.isALink));
    });

    test('a folder that is not empty', () async {
      File(at('elsewhere/notes.txt')).writeAsStringSync('mine');
      expect(
        await check(at('elsewhere')),
        refused(DestinationProblem.notEmpty),
      );
    });

    test('a lock file that is not empty', () async {
      File(at('elsewhere/plumo.lock')).writeAsStringSync('x');
      expect(
        await check(at('elsewhere')),
        refused(DestinationProblem.notEmpty),
      );
    });

    test('the source, inside it, or holding it', () async {
      expect(
        await check(at('source')),
        refused(DestinationProblem.sourceFolder),
      );
      expect(
        await check(at('source/inner')),
        refused(DestinationProblem.sourceFolder),
      );
      rules = DestinationRules(
        source: at('elsewhere/inner/source'),
        bootstrapFolder: rules.bootstrapFolder,
        programFolder: rules.programFolder,
        defaultRoot: rules.defaultRoot,
      );
      Directory(rules.source!).createSync(recursive: true);
      expect(
        await check(at('elsewhere/inner')),
        refused(DestinationProblem.sourceFolder),
      );
    });

    test('the source reached through a junction', () async {
      Link(at('alias')).createSync(at('source'));
      expect(
        await check(at('alias/inner')),
        refused(DestinationProblem.sourceFolder),
      );
    });

    test('the source in other letter case', () async {
      expect(
        await check(at('source').toUpperCase()),
        refused(DestinationProblem.sourceFolder),
      );
    });

    test('inside a vault, or holding one', () async {
      expect(
        await check(at('vaults/garden/data')),
        refused(DestinationProblem.vaultFolder),
      );
      expect(
        await check(at('vaults/garden')),
        refused(DestinationProblem.vaultFolder),
      );
      expect(
        await check(at('vaults')),
        refused(DestinationProblem.vaultFolder),
      );
    });

    test("Plumo's program folder", () async {
      expect(
        await check(at('program/data')),
        refused(DestinationProblem.programFolder),
      );
      expect(
        await check(at('program')),
        refused(DestinationProblem.programFolder),
      );
    });

    test(
      'the bootstrap folder, a folder holding it, or another inside it',
      () async {
        expect(
          await check(at('local/Plumo')),
          refused(DestinationProblem.bootstrapFolder),
        );
        expect(
          await check(at('local')),
          refused(DestinationProblem.bootstrapFolder),
        );
        expect(
          await check(at('local/Plumo/Other')),
          refused(DestinationProblem.bootstrapFolder),
        );
      },
    );

    test('paths that would be too long', () async {
      final String deep = 'indexes/${'x' * 120}/index.sqlite';
      final String folder = at('elsewhere/${'d' * 100}');
      expect(
        await check(folder, manifest: _manifest(longest: deep)),
        refused(DestinationProblem.pathTooLong),
      );
      // Even an empty root keeps room for the files that come later.
      expect(
        await check(
          at('elsewhere/${'d' * (maxPathLength - 40 - base.path.length)}'),
        ),
        refused(DestinationProblem.pathTooLong),
      );
    });

    test('too little or unknown free space', () async {
      volumes.facts = VolumeFacts(
        kind: DriveKind.fixed,
        fileSystem: 'NTFS',
        freeBytes: requiredFreeBytes(1000) - 1,
      );
      expect(
        await check(at('elsewhere/Data')),
        refused(DestinationProblem.notEnoughSpace),
      );
      volumes.facts = const VolumeFacts(
        kind: DriveKind.fixed,
        fileSystem: 'NTFS',
        freeBytes: null,
      );
      expect(
        await check(at('elsewhere/Data')),
        refused(DestinationProblem.notEnoughSpace),
      );
      volumes.facts = VolumeFacts(
        kind: DriveKind.fixed,
        fileSystem: 'NTFS',
        freeBytes: requiredFreeBytes(1000),
      );
      expect(await check(at('elsewhere/Data')), isA<DestinationAccepted>());
    });
  });

  group('creating', () {
    test('a new folder is created and probed, leaving it empty', () async {
      final String folder = at('elsewhere/Data');
      final DestinationAccepted accepted =
          await check(folder) as DestinationAccepted;
      final DestinationCreation made = await createDestination(
        folder,
        accepted,
      );
      expect(made, isA<DestinationReady>());
      expect((made as DestinationReady).created, isTrue);
      expect(Directory(folder).listSync(), isEmpty);
    });

    test('an existing folder is probed and kept', () async {
      final DestinationAccepted accepted =
          await check(at('elsewhere')) as DestinationAccepted;
      final DestinationCreation made = await createDestination(
        at('elsewhere'),
        accepted,
      );
      expect((made as DestinationReady).created, isFalse);
      expect(Directory(at('elsewhere')).listSync(), isEmpty);
    });

    test('a failed probe leaves an existing folder and its content', () async {
      final DestinationAccepted accepted =
          await check(at('elsewhere')) as DestinationAccepted;
      // The probe's name for this seed is taken by a folder.
      final String token = Random(7).nextInt(1 << 32).toRadixString(16);
      Directory(at('elsewhere/.plumo-probe-$token')).createSync();
      final DestinationCreation made = await createDestination(
        at('elsewhere'),
        accepted,
        random: Random(7),
      );
      expect(made, isA<DestinationNotWritable>());
      expect(
        Directory(at('elsewhere/.plumo-probe-$token')).existsSync(),
        isTrue,
      );
    });

    test(
      'a parent gone since the check is reported, nothing created',
      () async {
        final DestinationAccepted accepted =
            await check(at('elsewhere/Data')) as DestinationAccepted;
        Directory(at('elsewhere')).deleteSync();
        final DestinationCreation made = await createDestination(
          at('elsewhere/Data'),
          accepted,
        );
        expect(
          made,
          isA<DestinationNotWritable>().having(
            (n) => n.kind,
            'kind',
            FileFailureKind.missing,
          ),
        );
        expect(Directory(at('elsewhere')).existsSync(), isFalse);
      },
    );
  });

  group('Windows volume facts', () {
    test('of a folder on the system drive', () async {
      final VolumeFacts facts = await const Win32VolumeInspector().inspect(
        base.path,
      );
      expect(
        facts.kind,
        isIn(<DriveKind>[DriveKind.fixed, DriveKind.removable]),
      );
      expect(facts.fileSystem, isNotNull);
      expect(facts.freeBytes, greaterThan(0));
    });

    test('of a drive that is not there', () async {
      final String? letter = _missingDrive();
      if (letter == null) {
        markTestSkipped('every drive letter is in use');
        return;
      }
      final VolumeFacts facts = await const Win32VolumeInspector().inspect(
        '$letter:\\',
      );
      expect(facts.kind, DriveKind.unknown);
    });
  }, skip: Platform.isWindows ? false : 'Windows only');
}
