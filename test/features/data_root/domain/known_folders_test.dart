import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/domain/known_folders.dart';

/// Known folders answered from a map, as tests must: never the real
/// user profile.
final class _FakeKnownFolders implements KnownFolders {
  _FakeKnownFolders(this.answers);

  final Map<KnownFolder, KnownFolderLookup> answers;
  final List<KnownFolder> asked = <KnownFolder>[];

  @override
  KnownFolderLookup lookup(KnownFolder folder) {
    asked.add(folder);
    return answers[folder]!;
  }
}

void main() {
  late Directory temp;
  late String local;
  late String roaming;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_known_folders_');
    // A space, Cyrillic, and a supplementary character, as a profile may
    // have.
    local = p.join(temp.path, 'Local App \u{414}\u{430}\u{43D}\u{43E}');
    roaming = p.join(temp.path, 'Roaming \u{1D49C}');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  _FakeKnownFolders found() =>
      _FakeKnownFolders(<KnownFolder, KnownFolderLookup>{
        KnownFolder.localAppData: KnownFolderFound(
          KnownFolder.localAppData,
          local,
        ),
        KnownFolder.roamingAppData: KnownFolderFound(
          KnownFolder.roamingAppData,
          roaming,
        ),
      });

  test('derives every fixed place from the two folders', () {
    final WindowsDataRootLocations at = WindowsDataRootLocations.resolve(
      found(),
    ).locations!;
    final p.Context w = p.Context(style: p.Style.windows);
    expect(at.bootstrapFolder, w.join(local, 'Plumo'));
    expect(at.bootstrapFile, w.join(local, 'Plumo', 'bootstrap.json'));
    expect(at.instanceLockFile, w.join(local, 'Plumo', 'instance.lock'));
    expect(at.defaultRoot, w.join(local, 'Plumo', 'Data'));
    expect(at.legacyRoot, w.join(roaming, 'io.github.artemsuvorov', 'Plumo'));
  });

  test('the bootstrap is beside the default root, never inside it', () {
    final WindowsDataRootLocations at = WindowsDataRootLocations.resolve(
      found(),
    ).locations!;
    final p.Context w = p.Context(style: p.Style.windows);
    expect(w.isWithin(at.defaultRoot, at.bootstrapFile), isFalse);
    expect(w.isWithin(at.defaultRoot, at.instanceLockFile), isFalse);
    expect(w.isWithin(at.bootstrapFolder, at.defaultRoot), isTrue);
    expect(w.isWithin(at.legacyRoot, at.defaultRoot), isFalse);
  });

  test('resolving creates nothing, even where nothing exists yet', () {
    WindowsDataRootLocations.resolve(found());
    expect(temp.listSync(), isEmpty);
  });

  test('a failed lookup is reported; nothing is guessed in its place', () {
    for (final KnownFolder failing in KnownFolder.values) {
      final _FakeKnownFolders folders = found();
      final KnownFolderUnavailable failure = KnownFolderUnavailable(
        failing,
        'HRESULT 0x80070002',
      );
      folders.answers[failing] = failure;
      final ({
        WindowsDataRootLocations? locations,
        KnownFolderUnavailable? failed,
      })
      result = WindowsDataRootLocations.resolve(folders);
      expect(result.locations, isNull, reason: failing.name);
      expect(result.failed, same(failure), reason: failing.name);
    }
  });

  test('both folders are asked for, local first', () {
    final _FakeKnownFolders folders = found();
    WindowsDataRootLocations.resolve(folders);
    expect(folders.asked, <KnownFolder>[
      KnownFolder.localAppData,
      KnownFolder.roamingAppData,
    ]);
  });
}
