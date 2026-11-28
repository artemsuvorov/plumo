// A separate Plumo process for the data-root kill tests: it runs the real
// startup protocol and move over temporary folders, and is terminated by
// the test (TerminateProcess on Windows) at a step of the test's choosing,
// or at a random moment. Pure Dart (no Flutter), so it runs from the SDK.
//
// Argument: JSON
//   {"local": ..., "roaming": ..., "program": ...,
//    "op": "run" | "change" | "finish",
//    "destination": <for change>, "passed": <for finish>,
//    "pauseAt": <a step, optional>}
// It prints one JSON line per persisted step, {"step": ...}; at pauseAt it
// prints {"event": "paused"} and waits forever, to be killed there. At the
// end it prints {"event": "done", "state": <state type>}, releases its
// locks as a normal shutdown does, and exits 0.

import 'dart:convert';
import 'dart:io';

import 'package:plumo/features/data_root/application/data_root_manager.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/known_folders.dart';
import 'package:plumo/features/data_root/domain/volume_facts.dart';

final class _Folders implements KnownFolders {
  _Folders(this.local, this.roaming);

  final String local;
  final String roaming;

  @override
  KnownFolderLookup lookup(KnownFolder folder) => KnownFolderFound(
    folder,
    folder == KnownFolder.localAppData ? local : roaming,
  );
}

final class _Volumes implements VolumeInspector {
  @override
  Future<VolumeFacts> inspect(String folder) async => const VolumeFacts(
    kind: DriveKind.fixed,
    fileSystem: 'NTFS',
    freeBytes: 1 << 40,
  );
}

/// The registry area, checked as JSON, as the real one is.
final class _Registry implements DataArea {
  @override
  String get name => 'vaults';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => const <String>['vaults/registry.json'];

  @override
  Future<void> prepare() async {}

  @override
  Future<AreaValidation> validate(String root) async {
    final File file = File(resolveAreaPath(root, paths.single));
    try {
      jsonDecode(await file.readAsString());
      return const AreaValid();
    } on Object catch (error) {
      return AreaInvalid('$error');
    }
  }
}

void _emit(Map<String, Object?> line) => stdout.writeln(jsonEncode(line));

Future<void> main(List<String> args) async {
  final Map<String, Object?> config =
      jsonDecode(args.single) as Map<String, Object?>;
  final String? pauseAt = config['pauseAt'] as String?;
  final DataRootStartup startup = DataRootStartup.windows(
    knownFolders: _Folders(
      config['local']! as String,
      config['roaming']! as String,
    ),
    volumes: _Volumes(),
    programFolder: config['program']! as String,
    moveHook: (String step) async {
      _emit(<String, Object?>{'step': step});
      if (step == pauseAt) {
        _emit(<String, Object?>{'event': 'paused'});
        await stdout.flush();
        // Killed here. A pending timer keeps the process alive; a future
        // that never completes would not, and the process would exit.
        await Future<void>.delayed(const Duration(days: 1));
      }
    },
  );
  StartupState state = await startup.run();
  switch (config['op']) {
    case 'change':
      state = await startup.changeLocation(
        config['destination']! as String,
        areas: DataRootManager(<DataArea>[_Registry()]),
      );
    case 'finish':
      state = await startup.finishVerification(
        passed: config['passed']! as bool,
      );
  }
  _emit(<String, Object?>{
    'event': 'done',
    'state': state.runtimeType.toString(),
  });
  await stdout.flush();
  await startup.release();
  exit(0);
}
