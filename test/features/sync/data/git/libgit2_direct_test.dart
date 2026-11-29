import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git2dart_binaries/git2dart_binaries.dart' as bin;
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/data/git/libgit2_direct.dart';

import '../../support/git_fixtures.dart';

/// Regression tests of the three direct libgit2 calls (ADR-014, section 3).
/// They run in `flutter test` on Windows and on Ubuntu CI.
void main() {
  late Directory root;
  late g2.Repository repo;

  setUp(() {
    root = tempFolder('direct');
    repo = g2.Repository.init(path: root.path);
    addTearDown(repo.free);
  });

  g2.Oid commitAll(String message) {
    final g2.Index index = repo.index
      ..addAll(<String>['.'])
      ..write();
    final g2.Signature who = g2.Signature.create(
      name: 't',
      email: 't@example.invalid',
    );
    return g2.Commit.create(
      repo: repo,
      updateRef: 'HEAD',
      author: who,
      committer: who,
      message: message,
      tree: g2.Tree.lookup(repo: repo, oid: index.writeTree()),
      parents: repo.isBranchUnborn
          ? <g2.Commit>[]
          : <g2.Commit>[g2.Commit.lookup(repo: repo, oid: repo.head.target)],
    );
  }

  group('status', () {
    test('reports untracked files in nested folders, Cyrillic included', () {
      writeText(root.path, 'Ideas/Заметки/План.md', 'x\n');

      final List<StatusEntry> entries = statusOf(repo);

      expect(entries.map((StatusEntry e) => e.path), <String>[
        'Ideas/Заметки/План.md',
      ]);
      expect(entries.single.has(bin.git_status_t.GIT_STATUS_WT_NEW), isTrue);
    });

    test('git2dart 0.5.6 still omits untracked files: the workaround '
        'is needed', () {
      // If this starts failing, a git2dart release has fixed status, and
      // the workaround can go (ADR-014, section 3).
      writeText(root.path, 'a.md', 'x\n');

      expect(repo.status, isEmpty);
      expect(statusOf(repo), hasLength(1));
    });

    test('reports modified, deleted, and staged renames', () {
      writeText(root.path, 'keep.md', 'one\n');
      writeText(root.path, 'gone.md', 'two\n');
      writeText(root.path, 'old.md', 'three, long enough to be similar\n');
      commitAll('base');
      writeText(root.path, 'keep.md', 'one, changed\n');
      deleteFile(root.path, 'gone.md');
      File('${root.path}/old.md').renameSync('${root.path}/new.md');
      repo.index
        ..remove('old.md')
        ..add('new.md')
        ..write();

      final Map<String, StatusEntry> byPath = <String, StatusEntry>{
        for (final StatusEntry e in statusOf(repo)) e.path: e,
      };

      expect(
        byPath['keep.md']!.has(bin.git_status_t.GIT_STATUS_WT_MODIFIED),
        isTrue,
      );
      expect(
        byPath['gone.md']!.has(bin.git_status_t.GIT_STATUS_WT_DELETED),
        isTrue,
      );
      final StatusEntry renamed = byPath['new.md']!;
      expect(renamed.has(bin.git_status_t.GIT_STATUS_INDEX_RENAMED), isTrue);
      expect(renamed.headToIndex!.oldPath, 'old.md');
    });
  });

  group('compare-and-swap of a ref', () {
    const String ref = 'refs/heads/vaults/v1';

    test('moves only from the expected revision', () {
      writeText(root.path, 'a.md', '1\n');
      final g2.Oid first = commitAll('1');
      writeText(root.path, 'a.md', '2\n');
      final g2.Oid second = commitAll('2');

      expect(
        compareAndSwapRef(
          repo,
          ref,
          expected: null,
          next: first.sha,
          logMessage: 't',
        ),
        isTrue,
      );
      expect(
        compareAndSwapRef(
          repo,
          ref,
          expected: null,
          next: second.sha,
          logMessage: 't',
        ),
        isFalse,
        reason: 'it exists now',
      );
      expect(
        compareAndSwapRef(
          repo,
          ref,
          expected: second.sha,
          next: first.sha,
          logMessage: 't',
        ),
        isFalse,
        reason: 'it is not at the expected revision',
      );
      expect(g2.Reference.lookup(repo: repo, name: ref).target, first);
      expect(
        compareAndSwapRef(
          repo,
          ref,
          expected: first.sha,
          next: second.sha,
          logMessage: 't',
        ),
        isTrue,
      );
      expect(g2.Reference.lookup(repo: repo, name: ref).target, second);
    });
  });

  // Found by CI (2026-11-30): in flutter test on Linux,
  // Isolate.resolvePackageUriSync is unsupported, and the library is found
  // through the package configuration, as git2dart_binaries finds it.
  test('the binaries package is found, with the libraries it ships', () {
    final String? root = binariesPackageRoot();
    expect(root, isNotNull);
    expect(File(p.join(root!, 'linux', 'libgit2.so')).existsSync(), isTrue);
    expect(File(p.join(root, 'windows', 'libgit2.dll')).existsSync(), isTrue);
  });

  group('transport timeouts', () {
    test('uses the option numbers of libgit2 1.9', () {
      expect(
        bin.git_libgit2_opt_t.GIT_OPT_SET_SERVER_CONNECT_TIMEOUT.value,
        39,
      );
      expect(bin.git_libgit2_opt_t.GIT_OPT_GET_SERVER_TIMEOUT.value, 42);
    });

    test('are set and read back exactly, each in its own option', () {
      // Distinct values in each slot catch swapped options and argument
      // types that the variadic call might pass wrongly.
      setTransportTimeouts(
        const TransportTimeouts(
          connect: Duration(milliseconds: 1234),
          server: Duration(milliseconds: 56789),
        ),
      );
      expect(
        transportTimeouts(),
        const TransportTimeouts(
          connect: Duration(milliseconds: 1234),
          server: Duration(milliseconds: 56789),
        ),
      );

      setTransportTimeouts(TransportTimeouts.fixed);
      expect(transportTimeouts(), TransportTimeouts.fixed);
    });

    test('are never zero, which would mean none', () {
      expect(
        () => setTransportTimeouts(
          const TransportTimeouts(
            connect: Duration.zero,
            server: Duration.zero,
          ),
        ),
        throwsArgumentError,
      );
    });

    test('fixed values are finite and nonzero', () {
      expect(TransportTimeouts.fixed.connect, greaterThan(Duration.zero));
      expect(TransportTimeouts.fixed.server, greaterThan(Duration.zero));
    });
  });
}
