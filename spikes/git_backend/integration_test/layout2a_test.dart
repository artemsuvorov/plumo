// M5 slice 3 follow-up on a device: layout 2a (ADR-015) with both
// candidates. The Git directory lives in app support and is bare on disk;
// the vault lives in app documents (ADR-007) and is attached as the working
// tree in memory on every open. Checks: create, commit, status, reopen,
// nothing written into the vault, a moved vault, relink after the identity
// check, and a folder of another vault refused.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_backend/git2dart_backend.dart';
import 'package:git_backend/layout2a.dart';
import 'package:git_dart/git_dart.dart' as gd;
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const String idA = 'v7k2m9q4x1c8d5f3';
const String idB = 'h3n8p1r6t9w2y5z0';

void log(Object message) {
  // ignore: avoid_print
  print('PLUMO_M5_2A $message');
}

void writeNote(String root, String path, String text) {
  final File f = File(p.joinAll(<String>[root, ...path.split('/')]));
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(text);
}

/// The part every candidate must do: a small adapter per library.
abstract interface class Layout2a {
  String get name;
  void create(String gitDir, String branch);
  void attach(String gitDir, String workTree);
  void stageAll(List<String> paths);
  void commit(String message);
  List<String> status();
  Uint8List? headBlob(String path);
  void close();
}

class Git2dart2a implements Layout2a {
  late g2.Repository _repo;

  @override
  String get name => 'git2dart';

  @override
  void create(String gitDir, String branch) =>
      g2.Repository.init(path: gitDir, bare: true, initialHead: branch).free();

  @override
  void attach(String gitDir, String workTree) {
    _repo = g2.Repository.open(gitDir)..setWorkdir(path: workTree);
  }

  @override
  void stageAll(List<String> paths) {
    final g2.Index index = _repo.index;
    paths.forEach(index.add);
    index.write();
  }

  @override
  void commit(String message) {
    final g2.Signature who = g2.Signature.create(
      name: 'Spike',
      email: 'spike@example.invalid',
      time: 1763769600,
    );
    final g2.Tree tree = g2.Tree.lookup(
      repo: _repo,
      oid: _repo.index.writeTree(),
    );
    g2.Commit.create(
      repo: _repo,
      updateRef: 'HEAD',
      author: who,
      committer: who,
      message: message,
      tree: tree,
      parents: _repo.isBranchUnborn
          ? <g2.Commit>[]
          : <g2.Commit>[g2.Commit.lookup(repo: _repo, oid: _repo.head.target)],
    );
  }

  @override
  List<String> status() => <String>[
    for (final RawStatusEntry e in rawStatus(
      _repo,
      StatusOptionsMode.explicitFlags,
    ))
      porcelainOf(e),
  ]..sort();

  @override
  Uint8List? headBlob(String path) {
    final g2.Tree tree = g2.Commit.lookup(
      repo: _repo,
      oid: _repo.head.target,
    ).tree;
    return g2.Blob.lookup(repo: _repo, oid: tree[path].oid).contentBytes;
  }

  @override
  void close() => _repo.free();
}

class GitDart2a implements Layout2a {
  late gd.Repository _repo;

  @override
  String get name => 'git_dart';

  @override
  void create(String gitDir, String branch) =>
      gd.Repository.init(gitDir, bare: true, defaultBranch: branch).close();

  @override
  void attach(String gitDir, String workTree) {
    _repo = gd.Repository.at(gitDir, workTree: workTree)
      ..hooks = gd.HookRunner.none;
  }

  @override
  void stageAll(List<String> paths) => paths.forEach(_repo.stage);

  @override
  void commit(String message) => _repo.commitIndex(
    message: message,
    author: const gd.Identity(
      name: 'Spike',
      email: 'spike@example.invalid',
      seconds: 1763769600,
      timezone: '+0000',
    ),
  );

  @override
  List<String> status() =>
      _repo
          .status(collapseUntrackedDirectories: false)
          .entries
          .map((gd.StatusEntry e) => e.toString())
          .toList()
        ..sort();

  @override
  Uint8List? headBlob(String path) => _repo.readFile(path);

  @override
  void close() => _repo.close();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory docs;
  late Directory support;

  setUpAll(() async {
    await g2.PlatformSpecific.initialize();
    docs = Directory(
      p.join((await getApplicationDocumentsDirectory()).path, 'm5_2a'),
    );
    support = Directory(
      p.join((await getApplicationSupportDirectory()).path, 'm5_2a_sync'),
    );
  });

  for (final Layout2a Function() make in <Layout2a Function()>[
    Git2dart2a.new,
    GitDart2a.new,
  ]) {
    testWidgets('layout 2a with ${make().name}', (WidgetTester tester) async {
      final Layout2a git = make();
      for (final Directory d in <Directory>[docs, support]) {
        if (d.existsSync()) {
          d.deleteSync(recursive: true);
        }
        d.createSync(recursive: true);
      }
      final String vault = p.join(docs.path, 'Personal');
      final String gitDir = p.join(support.path, '$idA.git');
      writeNote(vault, 'Welcome.md', '# Welcome\r\nCRLF kept\r\n');
      writeNote(vault, 'Заметки/Идея.md', 'идея\n');
      VaultIdentity(idA).write(vault);
      const List<String> paths = <String>[
        '.plumo/vault.json',
        'Welcome.md',
        'Заметки/Идея.md',
      ];

      git.create(gitDir, 'vaults/$idA');
      SyncBinding binding = SyncBinding(
        bindingId: 'b1',
        vaultId: idA,
        gitDir: gitDir,
        workTree: vault,
      );
      expect(checkWorkTree(binding, vault), isA<WorkTreeOk>());
      git.attach(gitDir, vault);
      expect(git.status(), <String>[
        '?? .plumo/vault.json',
        '?? Welcome.md',
        '?? Заметки/Идея.md',
      ]);
      git.stageAll(paths);
      git.commit('first');
      expect(git.status(), isEmpty);
      expect(
        git.headBlob('Welcome.md'),
        '# Welcome\r\nCRLF kept\r\n'.codeUnits,
      );
      git.close();
      expect(File(p.join(vault, '.git')).existsSync(), isFalse);
      expect(Directory(p.join(vault, '.git')).existsSync(), isFalse);
      log('${git.name}: created, committed, nothing written into the vault');

      // Reopened, as after an app restart.
      git.attach(gitDir, vault);
      expect(git.status(), isEmpty);
      writeNote(vault, 'Welcome.md', '# Welcome\r\nCRLF kept\r\nedited\r\n');
      expect(git.status(), <String>[' M Welcome.md']);
      git.close();

      // The vault folder moves.
      final String moved = p.join(docs.path, 'Personal (moved)');
      Directory(vault).renameSync(moved);
      expect(checkWorkTree(binding, binding.workTree), isA<WorkTreeMissing>());
      // What the library would say if asked anyway (the check prevents it).
      Object attachedAnyway;
      try {
        git.attach(gitDir, vault);
        attachedAnyway = git.status();
        git.close();
      } on Object catch (error) {
        attachedAnyway = 'threw: $error';
      }
      log(
        '${git.name}: status on the missing folder if asked anyway: '
        '$attachedAnyway',
      );

      // Another vault is refused; the moved folder is accepted.
      final String other = p.join(docs.path, 'Work');
      writeNote(other, 'Plan.md', '# Plan\n');
      VaultIdentity(idB).write(other);
      expect(() => relink(binding, other), throwsStateError);
      binding = relink(binding, moved);
      git.attach(binding.gitDir, binding.workTree);
      expect(git.status(), <String>[' M Welcome.md']);
      git.close();
      log('${git.name}: relinked after the identity check; status intact');
    });
  }
}
