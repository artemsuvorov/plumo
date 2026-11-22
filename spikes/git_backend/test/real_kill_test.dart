// M5 slice 8: real process termination during a sync step and during its
// recovery, for both candidates, on ADR-015's layout.
//
// The Windows release build of the probe (build/windows/x64/runner/Release/
// git_backend.exe, built with `-t lib/main_probe.dart`) runs as the child:
// it performs the sync step (or a recovery), writes a marker on reaching the
// named point, and blocks there. The test then kills the process
// (Process.kill: TerminateProcess on Windows): no unwinding, no finally
// blocks, nothing flushed beyond what the code already flushed. A second
// child may recover and be killed in turn. Finally the test recovers in its
// own process and checks the end state against command-line Git.
//
// Power loss is a different failure and is not tested here: see the M5
// spike report.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/plumo_sync_hooks.dart';
import 'package:git_backend/sync_recovery.dart';
import 'package:git_backend/sync_repositories.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';

import 'support/sandbox.dart';

const String vaultId = 'v7k2m9q4x1c8d5f3';
const String branch = 'refs/heads/vaults/$vaultId';
const String remoteRef = 'refs/remotes/origin/vaults/$vaultId';
const String body =
    '# Title\n\nA paragraph long enough for rename detection to work.\n'
    'Another line, so the similarity score means something.\n'
    'And a third line for good measure.\n';
final String exe = p.join(
  Directory.current.path,
  'build',
  'windows',
  'x64',
  'runner',
  'Release',
  'git_backend.exe',
);

late Sandbox s;

final class Fixture {
  Fixture(this.gitDir, this.vault, this.support);
  final String gitDir;
  final String vault;
  final String support;
  String g(List<String> args) => s.git(<String>[
    '--git-dir=$gitDir',
    '--work-tree=$vault',
    ...args,
  ], cwd: vault);
}

Fixture setUpFixture() {
  final String remote = p.join(s.dir('remote'), 'vault.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'vaults/$vaultId', remote]);
  final String support = s.dir('support');
  final String gitDir = p.join(support, 'sync', 'b1.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'vaults/$vaultId', gitDir]);
  final String vault = s.dir('Vault');
  final Fixture f = Fixture(gitDir, vault, support);
  write(vault, 'Note.md', 'note\n');
  write(vault, 'Plan.md', 'plan\n');
  write(vault, 'Gone.md', 'gone soon\n');
  write(vault, 'Ren.md', body);
  write(vault, '.plumo/vault.json', '{"format": 1, "vaultId": "$vaultId"}\n');
  f.g(<String>['add', '-A']);
  f.g(<String>['commit', '-qm', 'base']);
  f.g(<String>['remote', 'add', 'origin', remote]);
  f.g(<String>['push', '-q', 'origin', 'HEAD:$branch']);
  final String b = s.dir('deviceB');
  s.git(<String>['clone', '-q', '-b', 'vaults/$vaultId', remote, '.'], cwd: b);
  write(b, 'Plan.md', 'plan\nedited on B\n');
  s.git(<String>['rm', '-q', 'Gone.md'], cwd: b);
  Directory(p.join(b, 'Moved')).createSync();
  s.git(<String>['mv', 'Ren.md', 'Moved/Ren.md'], cwd: b);
  write(b, 'New.md', '# New\nfrom B\n');
  s.git(<String>['add', '-A'], cwd: b);
  s.git(<String>['commit', '-qm', 'B'], cwd: b);
  s.git(<String>['push', '-q', 'origin', 'HEAD:$branch'], cwd: b);
  write(vault, 'Note.md', 'note\nedited on A\n');
  f.g(<String>['commit', '-qam', 'A']);
  f.g(<String>['fetch', '-q', 'origin', '$branch:$remoteRef']);
  return f;
}

/// Starts the release executable in [mode], waits until it reports
/// reaching [point], then kills it. Returns what the marker said.
Future<String> runAndKill(
  Fixture f,
  String candidate,
  String mode,
  String point,
) async {
  final File marker = File(p.join(s.root.path, 'marker-$mode.txt'));
  if (marker.existsSync()) {
    marker.deleteSync();
  }
  final File config = File(p.join(s.root.path, 'kill-$mode.json'))
    ..writeAsStringSync(
      jsonEncode(<String, String>{
        'mode': mode,
        'candidate': candidate,
        'gitDir': f.gitDir,
        'vault': f.vault,
        'support': f.support,
        'branch': branch,
        'remoteRef': remoteRef,
        'point': point,
        'marker': marker.path,
      }),
    );
  final Process child = await Process.start(
    exe,
    <String>[],
    environment: <String, String>{'PLUMO_M5_KILL_CONFIG': config.path},
  );
  final Stopwatch t = Stopwatch()..start();
  while (!marker.existsSync() && t.elapsed < const Duration(minutes: 2)) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  final String said = marker.existsSync()
      ? marker.readAsStringSync()
      : 'no marker';
  child.kill(ProcessSignal.sigkill);
  final int code = await child.exitCode;
  // ignore: avoid_print
  print('PLUMO_M5_KILL $candidate $mode at "$point": $said; exit code $code');
  return said;
}

void main() {
  final bool available = Platform.isWindows && File(exe).existsSync();
  setUp(() => s = Sandbox());
  tearDown(() => s.dispose());

  final List<({String sync, String? recover})> cases =
      <({String sync, String? recover})>[
        (sync: 'applying:2', recover: null),
        (sync: 'commit created', recover: null),
        (sync: 'committed', recover: 'advanced'),
        // Recovery skips paths already written, so its first write is
        // applying:0 again.
        (sync: 'applying:1', recover: 'applying:0'),
        (sync: 'advanced', recover: 'recounted'),
      ];

  for (final String candidate in <String>['git2dart', 'git_dart']) {
    for (final c in cases) {
      test(
        '$candidate: kill at "${c.sync}"'
        '${c.recover == null ? '' : ', then kill recovery at "${c.recover}"'}',
        () async {
          final Fixture f = setUpFixture();
          final String local = f.g(<String>['rev-parse', branch]).trim();
          final String remote = f.g(<String>['rev-parse', remoteRef]).trim();
          expect(
            await runAndKill(f, candidate, 'kill-sync', c.sync),
            'reached ${c.sync}',
          );
          if (c.recover != null) {
            expect(
              await runAndKill(f, candidate, 'kill-recover', c.recover!),
              'reached ${c.recover}',
            );
          }
          // Recover in this process, as the next start would.
          final SyncRepository repo = candidate == 'git2dart'
              ? Git2dartSyncRepo(gitDir: f.gitDir, workTree: f.vault)
              : GitDartSyncRepo(gitDir: f.gitDir, workTree: f.vault);
          final SerializedVaultStorage storage = SerializedVaultStorage(
            LocalVaultStorage(f.vault),
          );
          final SyncRunner runner = SyncRunner(
            storage: storage,
            repo: repo,
            records: SyncRecordStore(
              Directory(p.join(f.support, 'sync', 'b1.record')),
            ),
            hooks: PlumoSyncHooks(
              storage: storage,
              journals: FileLinkUpdateJournals(
                Directory(p.join(f.support, 'link_updates')),
              ),
              offers: FileLinkOfferStore(
                Directory(p.join(f.support, 'link_offers')),
              ),
              vault: 'v1',
            ),
          );
          final SyncResult r = await runner.recover();
          final SyncResult again = await runner.recover();
          repo.close();
          // ignore: avoid_print
          print('PLUMO_M5_KILL $candidate recovered: $r, then $again');
          expect(r, isA<SyncCompleted>());
          expect(again, isA<NothingToRecover>());
          final String head = f.g(<String>['rev-parse', branch]).trim();
          expect(
            f
                .g(<String>['rev-list', '--parents', '-n', '1', head])
                .trim()
                .split(' ')
                .skip(1),
            <String>[local, remote],
          );
          expect(
            f.g(<String>['rev-parse', '$head^{tree}']).trim(),
            f
                .g(<String>['merge-tree', '--write-tree', local, remote])
                .trim()
                .split('\n')
                .first,
          );
          expect(lines(f.g(<String>['status', '--porcelain'])), isEmpty);
          expect(
            s.git(<String>['--git-dir=${f.gitDir}', 'fsck'], allowFail: true),
            isNot(startsWith('ERROR')),
          );
          expect(
            f.g(<String>[
              'for-each-ref',
              '--format=%(refname)',
              'refs/plumo/',
            ]).trim(),
            isEmpty,
          );
        },
        skip: available
            ? false
            : 'needs the Windows release build of the probe',
        timeout: const Timeout(Duration(minutes: 6)),
      );
    }
  }
}
