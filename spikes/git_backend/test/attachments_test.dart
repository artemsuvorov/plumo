// M5 attachment evaluation (owner, 2026-11-22): what Git, Git LFS, and a
// content-addressed attachment layer do with binary attachments, measured on
// representative workloads, and what git2dart actually does in a Git LFS
// repository.
//
// Command-line Git 2.47.1 and git-lfs 3.6.0 are the reference here; they run
// on the Windows host only and exist on no Android device. git2dart is
// checked wherever Plumo would depend on it. Attachments are random bytes, as
// incompressible as JPEG, PNG, or PDF content; 6 MiB stands for a large
// phone photo. Remotes are local bare repositories reached through file://
// URLs, so Git uses its pack protocol and git-lfs its standalone file
// transfer, as against a server; hosting quotas are not exercised here.
//
// Results: "Attachments and synchronization architecture" in
// docs/spikes/M5-git-backend.md.
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git2dart_binaries/git2dart_binaries.dart' show libgit2Runtime;
import 'package:git_backend/git2dart_backend.dart';
import 'package:path/path.dart' as p;

const int kib = 1024;
const int mib = 1024 * kib;
const int imageSize = 6 * mib;
const String lfsPointerPrefix = 'version https://git-lfs.github.com/spec/v1\n';

late Lab lab;

void main() {
  setUp(() => lab = Lab());
  tearDown(() => lab.dispose());

  group('Git for the whole vault (command-line Git)', () {
    test('ten large images: the remote and every clone hold them in full', () {
      final String remote = lab.newRemote('remote.git');
      final String a = lab.clone(remote, 'a');
      for (int i = 0; i < 10; i++) {
        put(a, 'Assets/photo-$i.jpg', randomBytes(imageSize, i));
      }
      put(a, 'Trip.md', utf8.encode('![](Assets/photo-0.jpg)\n'));
      lab.commitAll(a, 'Add photos');
      final int pushed = lab.push(a);

      final int remoteBytes = sizeOf(p.join(lab.dir('remote.git'), 'objects'));
      final (String b, int cloned) = lab.cloneMeasured(remote, 'b');
      report(
        'W1 10 x 6 MiB: pushed ${mb(pushed)}, remote ${mb(remoteBytes)}, '
        'fresh clone received ${mb(cloned)}',
      );
      expect(File(p.join(b, 'Assets', 'photo-9.jpg')).lengthSync(), imageSize);
      expect(pushed, greaterThan(9.9 * imageSize));
      expect(remoteBytes, greaterThan(9.9 * imageSize));
      expect(cloned, greaterThan(9.9 * imageSize));
    });

    test(
      'replacing one image ten times: every version is kept and cloned',
      () async {
        final String remote = lab.newRemote('remote.git');
        final String a = lab.clone(remote, 'a');
        put(a, 'Assets/cover.jpg', randomBytes(imageSize, 100));
        lab.commitAll(a, 'Cover v0');
        lab.push(a);
        final (String b, _) = lab.cloneMeasured(remote, 'b');

        final List<int> fetched = <int>[];
        for (int v = 1; v <= 10; v++) {
          put(a, 'Assets/cover.jpg', randomBytes(imageSize, 100 + v));
          lab.commitAll(a, 'Cover v$v');
          lab.push(a);
          fetched.add(await lab.pull(b));
        }
        final String remoteDir = lab.dir('remote.git');
        final int remoteBytes = sizeOf(p.join(remoteDir, 'objects'));
        lab.git(<String>['gc', '-q', '--prune=now'], cwd: remoteDir);
        final int afterGc = sizeOf(p.join(remoteDir, 'objects'));
        final (_, int cloned) = lab.cloneMeasured(remote, 'c');
        report(
          'W2 11 versions of one 6 MiB image: each incremental fetch '
          '${fetched.map(mb).join('/')}, remote ${mb(remoteBytes)} '
          '(after gc ${mb(afterGc)}), fresh clone received ${mb(cloned)}',
        );
        for (final int f in fetched) {
          expect(f, greaterThan(0.99 * imageSize));
        }
        expect(afterGc, greaterThan(10.9 * imageSize));
        expect(cloned, greaterThan(10.9 * imageSize));
      },
    );

    test('small edits in an uncompressed file: deltas on the wire', () async {
      // A layered design file or an uncompressed TIFF, edited in place. A
      // re-saved JPEG or PDF changes almost every byte and behaves like W2.
      final String remote = lab.newRemote('remote.git');
      final String a = lab.clone(remote, 'a');
      final Uint8List board = randomBytes(imageSize, 7);
      put(a, 'Design/board.tiff', board);
      lab.commitAll(a, 'Board v0');
      lab.push(a);
      final (String b, _) = lab.cloneMeasured(remote, 'b');
      final String remoteDir = lab.dir('remote.git');
      final int before = sizeOf(p.join(remoteDir, 'objects'));

      final List<int> pushed = <int>[];
      final List<int> fetched = <int>[];
      for (int v = 1; v <= 10; v++) {
        board.setRange(
          v * 64 * kib,
          v * 64 * kib + 4 * kib,
          randomBytes(4 * kib, v),
        );
        put(a, 'Design/board.tiff', board);
        lab.commitAll(a, 'Board v$v');
        pushed.add(lab.push(a));
        fetched.add(await lab.pull(b));
      }
      final int grown = sizeOf(p.join(remoteDir, 'objects')) - before;
      lab.git(<String>['gc', '-q', '--prune=now'], cwd: remoteDir);
      final int afterGc = sizeOf(p.join(remoteDir, 'objects'));
      final (_, int cloned) = lab.cloneMeasured(remote, 'c');
      report(
        'W3 10 x 4 KiB edits of a 6 MiB file: pushes '
        '${pushed.map(kb).join('/')}, fetches ${fetched.map(kb).join('/')}, '
        'remote grew ${mb(grown)} before gc, ${mb(afterGc)} after gc, '
        'fresh clone received ${mb(cloned)}',
      );
      expect(pushed.every((int x) => x < 256 * kib), isTrue);
      expect(afterGc, lessThan(1.5 * imageSize));
    });

    test('identical attachments: stored once, but downloaded again', () async {
      final String remote = lab.newRemote('remote.git');
      final String a = lab.clone(remote, 'a');
      put(a, 'Welcome.md', utf8.encode('# Welcome\n'));
      lab.commitAll(a, 'Start');
      lab.push(a);
      final (String b, _) = lab.cloneMeasured(remote, 'b');

      // Both devices save the same scan: A in Assets, B at the same path and
      // once more under another name.
      final Uint8List scan = randomBytes(imageSize, 42);
      put(a, 'Assets/scan.pdf', scan);
      lab.commitAll(a, 'Scan on A');
      final int pushedA = lab.push(a);
      put(b, 'Assets/scan.pdf', scan);
      put(b, 'Inbox/scan copy.pdf', scan);
      lab.commitAll(b, 'Scan on B');

      final int fetchedB = await lab.fetch(b);
      final String merge = lab.git(<String>[
        'merge',
        '--no-edit',
        'origin/main',
      ], cwd: b).out;
      // What command-line Git would send for B's push, with its default
      // sparse walk and without it; then what git2dart actually sends.
      final int sparse = await lab.packSize(b, <String>[
        'HEAD',
        '^origin/main',
      ], sparse: true);
      final int full = await lab.packSize(b, <String>[
        'HEAD',
        '^origin/main',
      ], sparse: false);
      final String remoteDir = lab.dir('remote.git');
      final int before = sizeOf(p.join(remoteDir, 'objects'));
      final g2.Repository repo = g2.Repository.open(b);
      try {
        g2.Remote.lookup(
          repo: repo,
          name: 'origin',
        ).push(refspecs: <String>['refs/heads/main:refs/heads/main']);
      } finally {
        repo.free();
      }
      final int pushedB = sizeOf(p.join(remoteDir, 'objects')) - before;
      lab.git(<String>['gc', '-q', '--prune=now'], cwd: remoteDir);
      final int remoteBytes = sizeOf(p.join(remoteDir, 'objects'));
      report(
        'W4 one 6 MiB scan saved on two devices, three paths: A pushed '
        '${mb(pushedA)}, B fetched ${mb(fetchedB)} although it had the bytes; '
        'for B\'s push git would send ${kb(sparse)} (sparse walk, the default) or '
        '${kb(full)} (full walk), git2dart wrote ${kb(pushedB)}; remote after '
        'gc ${mb(remoteBytes)}',
      );
      expect(merge, isNot(contains('CONFLICT')));
      expect(fetchedB, greaterThan(0.99 * imageSize));
      expect(full, lessThan(64 * kib));
      expect(remoteBytes, lessThan(1.1 * imageSize));
    });

    test('one image replaced on two devices: a conflict Git cannot merge', () async {
      final String remote = lab.newRemote('remote.git');
      final String a = lab.clone(remote, 'a');
      final Uint8List v0 = randomBytes(imageSize, 200);
      put(a, 'Assets/cover.jpg', v0);
      lab.commitAll(a, 'Cover');
      lab.push(a);
      final (String b, _) = lab.cloneMeasured(remote, 'b');

      final Uint8List onA = randomBytes(imageSize, 201);
      final Uint8List onB = randomBytes(imageSize, 202);
      put(a, 'Assets/cover.jpg', onA);
      lab.commitAll(a, 'Cover on A');
      lab.push(a);
      put(b, 'Assets/cover.jpg', onB);
      lab.commitAll(b, 'Cover on B');
      await lab.fetch(b);
      final Run merge = lab.git(
        <String>['merge', '--no-edit', 'origin/main'],
        cwd: b,
        allowFail: true,
      );
      final Map<String, String> stages = <String, String>{
        for (final String line in lines(
          lab.git(<String>['ls-files', '-u'], cwd: b).out,
        ))
          line.split('\t').first.split(' ')[2]: line.split(' ')[1],
      };
      report(
        'W5 binary edited on two devices: '
        '${merge.out.split('\n').firstWhere((String l) => l.contains('CONFLICT'))}; '
        'index stages ${stages.keys.join(',')}',
      );
      expect(merge.code, isNot(0));
      expect(stages['1'], lab.hashOf(v0));
      expect(stages['2'], lab.hashOf(onB));
      expect(stages['3'], lab.hashOf(onA));
      // Git leaves this device's version in the working tree.
      expect(File(p.join(b, 'Assets', 'cover.jpg')).readAsBytesSync(), onB);
    });

    test('deleting attachments frees nothing on the remote or in clones', () {
      final String remote = lab.newRemote('remote.git');
      final String a = lab.clone(remote, 'a');
      for (int i = 0; i < 10; i++) {
        put(a, 'Assets/photo-$i.jpg', randomBytes(imageSize, i));
      }
      lab.commitAll(a, 'Add photos');
      lab.push(a);
      Directory(p.join(a, 'Assets')).deleteSync(recursive: true);
      put(a, 'Trip.md', utf8.encode('Photos removed.\n'));
      lab.commitAll(a, 'Remove photos');
      lab.push(a);
      final String remoteDir = lab.dir('remote.git');
      lab.git(<String>['gc', '-q', '--prune=now'], cwd: remoteDir);
      final int remoteBytes = sizeOf(p.join(remoteDir, 'objects'));
      final (String b, int cloned) = lab.cloneMeasured(remote, 'b');
      report(
        'W6 10 x 6 MiB deleted: remote after gc ${mb(remoteBytes)}, fresh '
        'clone received ${mb(cloned)} for a vault with no attachments',
      );
      expect(Directory(p.join(b, 'Assets')).existsSync(), isFalse);
      expect(remoteBytes, greaterThan(9.9 * imageSize));
      expect(cloned, greaterThan(9.9 * imageSize));
    });
  });

  group('Git LFS (command-line Git with git-lfs)', () {
    test('replacements live in the LFS store; a clone gets the current one', () {
      final String remote = lab.newRemote('remote.git');
      final String a = lab.clone(remote, 'a', lfs: true);
      lab.git(<String>['lfs', 'install', '--local'], cwd: a, lfs: true);
      lab.git(<String>['lfs', 'track', '*.jpg'], cwd: a, lfs: true);
      Uint8List current = randomBytes(imageSize, 100);
      put(a, 'Assets/cover.jpg', current);
      lab.commitAll(a, 'Cover v0', lfs: true);
      lab.push(a, lfs: true);
      for (int v = 1; v <= 10; v++) {
        current = randomBytes(imageSize, 100 + v);
        put(a, 'Assets/cover.jpg', current);
        lab.commitAll(a, 'Cover v$v', lfs: true);
        lab.push(a, lfs: true);
      }
      final String remoteDir = lab.dir('remote.git');
      final int remoteGit = sizeOf(p.join(remoteDir, 'objects'));
      final int remoteLfs = sizeOf(p.join(remoteDir, 'lfs', 'objects'));
      final (String c, int clonedGit) = lab.cloneMeasured(
        remote,
        'c',
        lfs: true,
      );
      final int clonedLfs = sizeOf(p.join(c, '.git', 'lfs', 'objects'));
      report(
        'L1 11 versions through LFS: remote Git objects ${kb(remoteGit)}, '
        'LFS store ${mb(remoteLfs)}; fresh clone received ${kb(clonedGit)} of '
        'Git objects and ${mb(clonedLfs)} of LFS objects',
      );
      expect(File(p.join(c, 'Assets', 'cover.jpg')).readAsBytesSync(), current);
      expect(remoteGit, lessThan(256 * kib));
      expect(remoteLfs, greaterThan(10.9 * imageSize));
      expect(clonedLfs, lessThan(1.1 * imageSize));
    });

    test('with hooks off, a push publishes pointers to objects never sent', () {
      // Plumo runs no hooks; git-lfs uploads from its pre-push hook.
      final String remote = lab.newRemote('remote.git');
      final String a = lab.clone(remote, 'a', lfs: true);
      lab.git(<String>['lfs', 'install', '--local'], cwd: a, lfs: true);
      lab.git(<String>['lfs', 'track', '*.jpg'], cwd: a, lfs: true);
      put(a, 'Assets/cover.jpg', randomBytes(imageSize, 1));
      lab.commitAll(a, 'Cover', lfs: true);
      final String noHooks = lab.dir('no-hooks');
      Directory(noHooks).createSync();
      lab.git(
        <String>[
          '-c',
          'core.hooksPath=$noHooks',
          'push',
          '-q',
          'origin',
          'HEAD:main',
        ],
        cwd: a,
        lfs: true,
      );

      final String remoteDir = lab.dir('remote.git');
      final Run clone = lab.git(
        <String>['clone', '-q', remote, lab.dir('c')],
        cwd: lab.root.path,
        lfs: true,
        allowFail: true,
      );
      final Run skip = lab.git(
        <String>['clone', '-q', remote, lab.dir('d')],
        cwd: lab.root.path,
        lfs: true,
        env: <String, String>{'GIT_LFS_SKIP_SMUDGE': '1'},
      );
      final String inTree = File(p.join(lab.dir('d'), 'Assets', 'cover.jpg'))
          .readAsStringSync();
      report(
        'L2 push without hooks: LFS store '
        '${sizeOf(p.join(remoteDir, 'lfs', 'objects'))} bytes; clone exit '
        '${clone.code}: ${clone.err.split('\n').firstWhere((String l) => l.isNotEmpty)}',
      );
      expect(sizeOf(p.join(remoteDir, 'lfs', 'objects')), 0);
      expect(clone.code, isNot(0));
      expect(skip.code, 0);
      expect(inTree, startsWith(lfsPointerPrefix));
    });
  });

  group('git2dart 0.5.6 (libgit2 1.9.7) in an LFS repository', () {
    test('libgit2 has its built-in filters but none named lfs', () {
      g2.Repository.init(path: lab.dir('x')).free();
      expect(filterRegistered('crlf'), isTrue);
      expect(filterRegistered('ident'), isTrue);
      expect(filterRegistered('lfs'), isFalse);
    });

    test(
      'status: clean on the stat cache, modified once the file is rewritten',
      () {
        final String a = lab.lfsRepoWithPhoto('a');
        final g2.Repository repo = g2.Repository.open(a);
        try {
          List<String> status() => <String>[
            ...rawStatus(
              repo,
              StatusOptionsMode.explicitFlags,
            ).map(porcelainOf),
          ];
          final List<String> first = status();

          // The same bytes written again: only the timestamps change.
          final File photo = File(p.join(a, 'Assets', 'photo.jpg'));
          photo.writeAsBytesSync(photo.readAsBytesSync(), flush: true);
          photo.setLastModifiedSync(DateTime.now());
          final List<String> rewritten = status();
          final String cli = lab
              .git(<String>['status', '--porcelain'], cwd: a, lfs: true)
              .out;
          report(
            'G1 git2dart status in an LFS repository: $first before, '
            '$rewritten after rewriting the same bytes; git with git-lfs: '
            '"${cli.trim()}"',
          );
          expect(first, isEmpty);
          expect(rewritten, <String>[' M Assets/photo.jpg']);
          expect(cli.trim(), isEmpty);
        } finally {
          repo.free();
        }
      },
    );

    test('staging stores the whole file where git-lfs stores a pointer', () {
      final String a = lab.lfsRepoWithPhoto('a');
      put(a, 'Assets/by-git2dart.jpg', randomBytes(imageSize, 3));
      put(a, 'Assets/by-git.jpg', randomBytes(imageSize, 4));
      final g2.Repository repo = g2.Repository.open(a);
      try {
        final g2.Index index = repo.index;
        index.add('Assets/by-git2dart.jpg');
        index.write();
      } finally {
        repo.free();
      }
      lab.git(<String>['add', 'Assets/by-git.jpg'], cwd: a, lfs: true);
      int staged(String path) => int.parse(
        lab.git(<String>['cat-file', '-s', ':$path'], cwd: a).out.trim(),
      );
      report(
        'G2 staged blob size: git2dart ${staged('Assets/by-git2dart.jpg')} '
        'bytes, git with git-lfs ${staged('Assets/by-git.jpg')} bytes',
      );
      expect(staged('Assets/by-git2dart.jpg'), imageSize);
      expect(staged('Assets/by-git.jpg'), lessThan(200));
    });

    test('clone writes pointer text into the working tree', () {
      final String remote = lab.newRemote('remote.git');
      final String a = lab.lfsRepoWithPhoto('a');
      lab.git(<String>['remote', 'add', 'origin', remote], cwd: a);
      lab.push(a, lfs: true);
      final g2.Repository clone = g2.Repository.clone(
        url: lab.dir('remote.git'),
        localPath: lab.dir('g'),
      );
      clone.free();
      final String inTree = File(p.join(lab.dir('g'), 'Assets', 'photo.jpg'))
          .readAsStringSync();
      report('G3 git2dart clone of an LFS repository: "${inTree.trim()}"');
      expect(inTree, startsWith(lfsPointerPrefix));
    });
  });

  group('Plumo-owned attachment references (prototype)', () {
    test('LFS pointers built in memory, the object sent by Plumo itself', () {
      // Device A's vault holds the photo as an ordinary file. Plumo stores
      // the object under its SHA-256 in the remote's LFS store (standing in
      // for an upload through the LFS batch API) and commits a pointer blob
      // built in memory: no clean filter, no hook, no checkout.
      final String remote = lab.newRemote('remote.git');
      final String remoteDir = lab.dir('remote.git');
      final String vaultA = lab.dir('vault-a');
      final Uint8List photo = randomBytes(imageSize, 5);
      put(vaultA, 'Assets/photo.jpg', photo);
      put(vaultA, 'Trip.md', utf8.encode('![](Assets/photo.jpg)\n'));

      final ObjectStore store = ObjectStore(
        p.join(remoteDir, 'lfs', 'objects'),
      );
      final String oid = store.put(
        File(p.join(vaultA, 'Assets', 'photo.jpg')).readAsBytesSync(),
      );
      final g2.Repository repo = g2.Repository.init(
        path: lab.dir('a.git'),
        bare: true,
        initialHead: 'main',
      );
      try {
        g2.Oid blob(String text) => g2.Blob.create(repo: repo, content: text);
        final g2.TreeBuilder assets = g2.TreeBuilder(repo: repo)
          ..add(
            filename: 'photo.jpg',
            oid: blob(lfsPointer(oid, photo.length)),
            filemode: g2.GitFilemode.blob,
          );
        final g2.TreeBuilder root = g2.TreeBuilder(repo: repo)
          ..add(
            filename: '.gitattributes',
            oid: blob('*.jpg filter=lfs diff=lfs merge=lfs -text\n'),
            filemode: g2.GitFilemode.blob,
          )
          ..add(
            filename: 'Assets',
            oid: assets.write(),
            filemode: g2.GitFilemode.tree,
          )
          ..add(
            filename: 'Trip.md',
            oid: g2.Blob.createFromDisk(
              repo: repo,
              path: p.join(vaultA, 'Trip.md'),
            ),
            filemode: g2.GitFilemode.blob,
          );
        final g2.Signature who = g2.Signature.create(
          name: 'Spike',
          email: 'spike@example.invalid',
          time: 1763769600,
        );
        g2.Commit.create(
          repo: repo,
          updateRef: 'refs/heads/main',
          author: who,
          committer: who,
          message: 'Add photo',
          tree: g2.Tree.lookup(repo: repo, oid: root.write()),
          parents: <g2.Commit>[],
        );
        g2.Remote.create(
          repo: repo,
          name: 'origin',
          url: remoteDir,
        ).push(refspecs: <String>['refs/heads/main:refs/heads/main']);
      } finally {
        repo.free();
      }

      // Command-line Git with git-lfs clones it as an ordinary LFS
      // repository and gets the real photo.
      final (String c, _) = lab.cloneMeasured(remote, 'c', lfs: true);
      expect(File(p.join(c, 'Assets', 'photo.jpg')).readAsBytesSync(), photo);

      // Device B, git2dart only: fetch the Git objects, read the pointer from
      // the tree, fetch and verify the object, write the ordinary file.
      final g2.Repository b = g2.Repository.clone(
        url: remoteDir,
        localPath: lab.dir('b.git'),
        bare: true,
      );
      final String vaultB = lab.dir('vault-b');
      try {
        final g2.Tree tree = g2.Commit.lookup(repo: b, oid: b.head.target).tree;
        final String pointer = utf8.decode(
          g2.Blob.lookup(
            repo: b,
            oid: tree['Assets/photo.jpg'].oid,
          ).contentBytes,
        );
        final String wanted = RegExp(
          r'^oid sha256:([0-9a-f]{64})$',
          multiLine: true,
        ).firstMatch(pointer)!.group(1)!;
        put(vaultB, 'Assets/photo.jpg', store.get(wanted));
      } finally {
        b.free();
      }
      final int remoteGit = sizeOf(p.join(remoteDir, 'objects'));
      report(
        'P1 Plumo-built pointer: remote Git objects ${kb(remoteGit)}, git-lfs '
        'clone and git2dart device both got the photo',
      );
      expect(
        File(p.join(vaultB, 'Assets', 'photo.jpg')).readAsBytesSync(),
        photo,
      );
      expect(remoteGit, lessThan(64 * kib));
    });

    test('content-addressed store: one upload per content, collectable', () {
      final ObjectStore store = ObjectStore(lab.dir('store'));
      final Uint8List scan = randomBytes(imageSize, 42);
      // Two devices and three paths, one content.
      final Map<String, String> onA = <String, String>{
        'Assets/scan.pdf': store.put(scan),
      };
      final Map<String, String> onB = <String, String>{
        'Assets/scan.pdf': store.put(scan),
        'Inbox/scan copy.pdf': store.put(scan),
      };
      expect(onA['Assets/scan.pdf'], onB['Inbox/scan copy.pdf']);
      expect(store.uploads, 1);

      // Eleven versions of a cover; each manifest is one synced state.
      final List<Map<String, String>> manifests = <Map<String, String>>[];
      for (int v = 0; v <= 10; v++) {
        manifests.add(<String, String>{
          ...onB,
          'Assets/cover.jpg': store.put(randomBytes(imageSize, 100 + v)),
        });
      }
      final int before = store.bytes;
      // Keep what the last three synced states reference.
      final int freed = store.collect(<String>{
        for (final Map<String, String> m in manifests.skip(8)) ...m.values,
      });
      report(
        'P2 store: one scan at 3 paths on 2 devices uploaded once; 11 cover '
        'versions; ${mb(before)} before collection, ${mb(freed)} freed '
        'keeping the last 3 states',
      );
      expect(store.uploads, 12);
      expect(freed, 8 * imageSize);
      for (final Map<String, String> m in manifests.skip(8)) {
        for (final String oid in m.values) {
          expect(store.get(oid), isNotEmpty);
        }
      }
    });
  });
}

/// A content-addressed object store in a folder, laid out as git-lfs lays
/// out its store (`aa/bb/<sha256>`). Writes are atomic; reads are verified.
final class ObjectStore {
  ObjectStore(this.root);

  final String root;
  int uploads = 0;

  String _path(String oid) =>
      p.join(root, oid.substring(0, 2), oid.substring(2, 4), oid);

  int get bytes => sizeOf(root);

  /// Stores [content] unless the store already has it; returns its ID.
  String put(Uint8List content) {
    final String oid = sha256.convert(content).toString();
    final File target = File(_path(oid));
    if (target.existsSync()) {
      return oid;
    }
    target.parent.createSync(recursive: true);
    final File temp = File('${target.path}.tmp')
      ..writeAsBytesSync(content, flush: true);
    temp.renameSync(target.path);
    uploads++;
    return oid;
  }

  Uint8List get(String oid) {
    final Uint8List content = File(_path(oid)).readAsBytesSync();
    if (sha256.convert(content).toString() != oid) {
      throw StateError('object $oid is corrupt');
    }
    return content;
  }

  /// Deletes every object not in [live]; returns the bytes freed.
  int collect(Set<String> live) {
    int freed = 0;
    for (final FileSystemEntity e in Directory(
      root,
    ).listSync(recursive: true)) {
      if (e is File && !live.contains(p.basename(e.path))) {
        freed += e.lengthSync();
        e.deleteSync();
      }
    }
    return freed;
  }
}

String lfsPointer(String oid, int size) =>
    '${lfsPointerPrefix}oid sha256:$oid\nsize $size\n';

bool filterRegistered(String name) {
  final Pointer<Char> n = name.toNativeUtf8(allocator: calloc).cast();
  try {
    return libgit2Runtime.bindings.git_filter_lookup(n) != nullptr;
  } finally {
    calloc.free(n);
  }
}

typedef Run = ({int code, String out, String err});

/// A temp folder with command-line Git whose system configuration is off and
/// whose global configuration is the spike's own: a fixed identity, `main`,
/// no line-ending conversion, and, for LFS runs, git-lfs's filter.
final class Lab {
  Lab() : root = Directory.systemTemp.createTempSync('plumo_m5_att_') {
    _plain = File(p.join(root.path, 'plain.cfg'))..writeAsStringSync(_base);
    _lfs = File(p.join(root.path, 'lfs.cfg'))
      ..writeAsStringSync('$_base$_lfsFilter');
  }

  static const String _base =
      '[user]\n\tname = Spike\n\temail = spike@example.invalid\n'
      '[init]\n\tdefaultBranch = main\n'
      '[core]\n\tautocrlf = false\n';
  static const String _lfsFilter =
      '[filter "lfs"]\n\tclean = git-lfs clean -- %f\n'
      '\tsmudge = git-lfs smudge -- %f\n\tprocess = git-lfs filter-process\n'
      '\trequired = true\n';

  final Directory root;
  late final File _plain;
  late final File _lfs;

  String dir(String name) => p.join(root.path, name);

  Run git(
    List<String> args, {
    required String cwd,
    bool lfs = false,
    bool allowFail = false,
    Map<String, String> env = const <String, String>{},
  }) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: cwd,
      environment: <String, String>{
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_CONFIG_GLOBAL': (lfs ? _lfs : _plain).path,
        ...env,
      },
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0 && !allowFail) {
      throw StateError('git ${args.join(' ')}: ${r.stderr}');
    }
    return (code: r.exitCode, out: r.stdout as String, err: r.stderr as String);
  }

  /// A new bare remote; returns its file:// URL.
  String newRemote(String name) {
    git(<String>['init', '-q', '--bare', dir(name)], cwd: root.path);
    return Uri.file(dir(name)).toString();
  }

  String clone(String url, String name, {bool lfs = false}) {
    git(<String>['clone', '-q', url, dir(name)], cwd: root.path, lfs: lfs);
    return dir(name);
  }

  /// Clones and returns the folder and the bytes of Git objects received.
  (String, int) cloneMeasured(String url, String name, {bool lfs = false}) {
    final Run r = git(
      <String>['clone', '--progress', url, dir(name)],
      cwd: root.path,
      lfs: lfs,
    );
    return (dir(name), transferred(r.err));
  }

  void commitAll(String cwd, String message, {bool lfs = false}) {
    git(<String>['add', '-A'], cwd: cwd, lfs: lfs);
    git(<String>['commit', '-q', '-m', message], cwd: cwd, lfs: lfs);
  }

  /// Pushes HEAD to `main`; returns the bytes of Git objects written.
  int push(String cwd, {bool lfs = false}) => transferred(
    git(
      <String>['push', '--progress', 'origin', 'HEAD:main'],
      cwd: cwd,
      lfs: lfs,
    ).err,
  );

  /// Fetches `main`; returns the bytes of the pack the remote sends. Git
  /// prints no transfer size for small fetches, so the size is that of the
  /// thin pack the remote's `pack-objects` builds for this fetch, as
  /// `upload-pack` would, with the device's last fetched tip as the base.
  Future<int> fetch(String cwd) async {
    final String remoteDir = Uri.parse(
      git(<String>['config', 'remote.origin.url'], cwd: cwd).out.trim(),
    ).toFilePath();
    final Run old = git(
      <String>['rev-parse', '--verify', '-q', 'refs/remotes/origin/main'],
      cwd: cwd,
      allowFail: true,
    );
    final int size = await packSize(remoteDir, <String>[
      'main',
      if (old.code == 0) '^${old.out.trim()}',
    ]);
    git(<String>['fetch', '-q', 'origin'], cwd: cwd);
    return size;
  }

  Future<int> pull(String cwd) async {
    final int received = await fetch(cwd);
    git(<String>['merge', '-q', '--ff-only', 'origin/main'], cwd: cwd);
    return received;
  }

  /// Bytes of the thin pack command-line Git in [cwd] builds for [revs]
  /// (such as `HEAD` and `^<base>`), as a push or fetch would send it.
  /// [sparse] null leaves Git's default (the sparse walk).
  Future<int> packSize(String cwd, List<String> revs, {bool? sparse}) async {
    final Process proc = await Process.start(
      'git',
      <String>[
        'pack-objects',
        '--revs',
        '--thin',
        '--stdout',
        '-q',
        if (sparse != null) sparse ? '--sparse' : '--no-sparse',
      ],
      workingDirectory: cwd,
      environment: <String, String>{
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_CONFIG_GLOBAL': _plain.path,
      },
    );
    proc.stdin.write('${revs.join('\n')}\n');
    await proc.stdin.close();
    final int size = await proc.stdout.fold<int>(
      0,
      (int n, List<int> chunk) => n + chunk.length,
    );
    await proc.stderr.drain<void>();
    if (await proc.exitCode != 0) {
      throw StateError('git pack-objects failed');
    }
    return size;
  }

  /// A repository made by command-line Git with git-lfs, tracking `*.jpg`,
  /// with one committed photo whose timestamps are an hour old, so that the
  /// index's stat data is not racy.
  String lfsRepoWithPhoto(String name) {
    final String a = dir(name);
    git(<String>['init', '-q', a], cwd: root.path, lfs: true);
    git(<String>['lfs', 'install', '--local'], cwd: a, lfs: true);
    git(<String>['lfs', 'track', '*.jpg'], cwd: a, lfs: true);
    put(a, 'Assets/photo.jpg', randomBytes(imageSize, 9));
    final DateTime old = DateTime.now().subtract(const Duration(hours: 1));
    File(p.join(a, 'Assets', 'photo.jpg')).setLastModifiedSync(old);
    File(p.join(a, '.gitattributes')).setLastModifiedSync(old);
    commitAll(a, 'Photo', lfs: true);
    return a;
  }

  /// Git's blob ID for [content].
  String hashOf(Uint8List content) {
    final File f = File(p.join(root.path, 'hash.tmp'))
      ..writeAsBytesSync(content);
    return git(<String>['hash-object', f.path], cwd: root.path).out.trim();
  }

  void dispose() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // A library may still hold a handle on Windows.
    }
  }
}

/// Bytes from Git's last "Receiving", "Unpacking", or "Writing objects"
/// progress line; 0 when nothing was transferred.
int transferred(String progress) {
  final RegExpMatch? m = RegExp(
    r'(?:Receiving|Unpacking|Writing) objects: 100% \(\d+/\d+\), ([\d.]+) (bytes|KiB|MiB|GiB)',
  ).allMatches(progress).lastOrNull;
  if (m == null) {
    return 0;
  }
  final double n = double.parse(m.group(1)!);
  return switch (m.group(2)) {
    'KiB' => (n * kib).round(),
    'MiB' => (n * mib).round(),
    'GiB' => (n * 1024 * mib).round(),
    _ => n.round(),
  };
}

Uint8List randomBytes(int length, int seed) {
  final Random r = Random(seed);
  final Uint8List b = Uint8List(length);
  for (int i = 0; i < length; i++) {
    b[i] = r.nextInt(256);
  }
  return b;
}

void put(String root, String path, List<int> bytes) {
  final File f = File(p.joinAll(<String>[root, ...path.split('/')]));
  f.parent.createSync(recursive: true);
  f.writeAsBytesSync(bytes, flush: true);
}

int sizeOf(String path) {
  final Directory d = Directory(path);
  if (!d.existsSync()) {
    return 0;
  }
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File) {
      total += e.lengthSync();
    }
  }
  return total;
}

List<String> lines(String out) =>
    out.split('\n').where((String l) => l.isNotEmpty).toList();

String mb(int bytes) => '${(bytes / mib).toStringAsFixed(1)} MiB';
String kb(int bytes) => '${(bytes / kib).toStringAsFixed(1)} KiB';

void report(String line) => stdout.writeln('[attachments] $line');
