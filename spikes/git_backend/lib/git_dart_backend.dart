// M5 slice 2: LocalGitBackend over git_dart 0.4.0 (pure Dart).
//
// git_dart runs a repository's hooks by default (`HookRunner.disk`). A vault
// repository must never run scripts, so every repository this backend opens
// or creates gets `HookRunner.none` before anything else happens.

import 'dart:io';
import 'dart:typed_data';

import 'package:git_dart/git_dart.dart';
import 'package:path/path.dart' as p;

import 'local_backend.dart';

class GitDartBackend implements LocalGitBackend {
  late Repository _repo;

  @override
  String get name => 'git_dart';

  /// git_dart 0.4.0's status has no option to list ignored files.
  @override
  bool get reportsIgnored => false;

  @override
  final Map<String, String?> configWrittenByInit = <String, String?>{};

  /// The hook runner of the open repository, for the hook test.
  HookRunner get hooks => _repo.hooks;

  @override
  void init(String root, {required bool ignoreCase}) {
    _repo = Repository.init(root, defaultBranch: 'main');
    _repo.hooks = HookRunner.none;
    final String configFile = p.join(_repo.gitDirectory, 'config');
    final String written = File(configFile).readAsStringSync();
    for (final String key in fixtureConfig(ignoreCase: ignoreCase).keys) {
      final String name = key.split('.').last;
      configWrittenByInit[key] = RegExp(
        '^\\s*$name\\s*=\\s*(.*)\$',
        multiLine: true,
        caseSensitive: false,
      ).firstMatch(written)?.group(1)?.trim();
    }
    final ConfigWriter writer = ConfigWriter(_repo.gitDirectory);
    fixtureConfig(ignoreCase: ignoreCase).forEach((String key, String value) {
      writer.set(key, value, ConfigScope.local);
    });
    _repo.reloadConfig();
  }

  /// Opens an existing repository with hooks off, as Plumo would.
  void open(String root) {
    _repo = Repository.open(root);
    _repo.hooks = HookRunner.none;
  }

  @override
  void stage(String path) => _repo.stage(path);

  @override
  void stageRemoval(String path) => _repo.removeFromIndex(path);

  @override
  void commit(String message) {
    const Identity who = Identity(
      name: spikeName,
      email: spikeEmail,
      seconds: spikeTime,
      timezone: '+0000',
    );
    _repo.commitIndex(message: message, author: who, committer: who);
  }

  @override
  List<StatusLine> status() => sortedStatus(
    _repo
        .status(collapseUntrackedDirectories: false, detectRenames: true)
        .entries
        .map((StatusEntry e) => e.toString()),
  );

  @override
  Uint8List? headBlob(String path) =>
      _repo.headId == null ? null : _repo.readFile(path);

  @override
  Uint8List? indexBlob(String path) {
    final GitIndex? index = _repo.index;
    if (index == null) {
      return null;
    }
    for (final IndexEntry entry in index.entries) {
      if (entry.path == path && !entry.isConflicted) {
        return _repo.objects.readTyped<Blob>(entry.id).content;
      }
    }
    return null;
  }

  @override
  List<String> indexPaths() => <String>[
    for (final IndexEntry e in _repo.index?.entries ?? <IndexEntry>[]) e.path,
  ]..sort();

  /// The open repository, for the findings tests.
  Repository get repository => _repo;

  @override
  void close() => _repo.close();
}
