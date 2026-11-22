// M5 slice 7: a sync step and Plumo's own state, for both candidates, on
// ADR-015's layout (bare Git directory, vault attached in memory).
//
// Link-update journals (ADR-013): an interrupted or unreadable journal
// blocks the sync before any vault or repository change; the check is made
// inside the exclusive steps, so a link update that starts after the sync's
// first look, or between its apply and its commit, is caught; recovery
// waits while a journal is unfinished.
//
// Relocation offers (ADR-011, section 8): after a sync, and after recovery
// rolls one forward, the pending offers are counted again from the current
// files with Plumo's NoteService. Every offer pending before the sync is
// reported (still pending with its new counts, or no longer offered);
// none is accepted or dropped silently. The recount survives a crash after
// the branch moved and is idempotent.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/history_readers.dart';
import 'package:git_backend/merge_inputs.dart';
import 'package:git_backend/plumo_sync_hooks.dart';
import 'package:git_backend/sync_apply.dart';
import 'package:git_backend/sync_recovery.dart';
import 'package:git_backend/sync_repositories.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/application/link_offer_store.dart';
import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import 'support/sandbox.dart';

const String vaultId = 'v7k2m9q4x1c8d5f3';
const String branch = 'refs/heads/vaults/$vaultId';
const String plumoVault = 'v1';

late Sandbox s;

final class Fixture {
  Fixture(this.gitDir, this.vault, this.support);
  final String gitDir;
  final String vault;
  final String support;

  String get recordDir => p.join(support, 'sync', 'b1.record');
  String get journalsDir => p.join(support, 'link_updates');
  String get offersDir => p.join(support, 'link_offers');

  String g(List<String> args) => s.git(<String>[
    '--git-dir=$gitDir',
    '--work-tree=$vault',
    ...args,
  ], cwd: vault);

  String get local => g(<String>['rev-parse', branch]).trim();
  String get remote =>
      g(<String>['rev-parse', 'refs/remotes/origin/vaults/$vaultId']).trim();

  /// Every file of the vault with its bytes, to prove nothing changed.
  Map<String, String> snapshot() => <String, String>{
    for (final FileSystemEntity e in Directory(vault).listSync(recursive: true))
      if (e is File)
        p.relative(e.path, from: vault).replaceAll(r'\', '/'): base64.encode(
          e.readAsBytesSync(),
        ),
  };
}

/// A renames Plan to Roadmap and Keep to Kept through Plumo (two pending
/// offers); B, meanwhile, fixes the links to Keep and adds a second broken
/// link to Plan.
Future<Fixture> setUpFixture() async {
  final String remote = p.join(s.dir('remote'), 'vault.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'vaults/$vaultId', remote]);
  final String support = s.dir('support');
  final String gitDir = p.join(support, 'sync', 'b1.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'vaults/$vaultId', gitDir]);
  final String vault = s.dir('Vault');
  final Fixture f = Fixture(gitDir, vault, support);
  write(vault, 'Plan.md', '# Plan\n');
  write(vault, 'Keep.md', '# Keep\n');
  write(vault, 'Index.md', 'See [[Plan]].\n');
  write(vault, 'Links.md', 'See [[Keep]].\n');
  write(vault, '.plumo/vault.json', '{"format": 1, "vaultId": "$vaultId"}\n');
  f.g(<String>['add', '-A']);
  f.g(<String>['commit', '-qm', 'base']);
  f.g(<String>['remote', 'add', 'origin', remote]);
  f.g(<String>['push', '-q', 'origin', 'HEAD:$branch']);

  final String b = s.dir('deviceB');
  s.git(<String>['clone', '-q', '-b', 'vaults/$vaultId', remote, '.'], cwd: b);
  write(b, 'Index.md', 'See [[Plan]].\nAnd [[Plan]] again.\n');
  write(b, 'Links.md', 'See [[Kept]].\n');
  s.git(<String>['commit', '-qam', 'B'], cwd: b);
  s.git(<String>['push', '-q', 'origin', 'HEAD:$branch'], cwd: b);

  // A renames through Plumo, which records two offers.
  final NoteService notes = NoteService(
    SerializedVaultStorage(LocalVaultStorage(vault)),
    linkJournals: FileLinkUpdateJournals(Directory(f.journalsDir)),
    vault: plumoVault,
    linkOffers: FileLinkOfferStore(Directory(f.offersDir)),
  );
  await notes.loadLinkOffers();
  await notes.rename(VaultPath.parse('Plan.md'), 'Roadmap');
  await notes.rename(VaultPath.parse('Keep.md'), 'Kept');
  await notes.linkOffersReady();
  expect(notes.linkOffers.length, 2);
  f.g(<String>['add', '-A']);
  f.g(<String>['commit', '-qm', 'A renames']);
  f.g(<String>[
    'fetch',
    '-q',
    'origin',
    '$branch:refs/remotes/origin/vaults/$vaultId',
  ]);
  return f;
}

SyncRepository repoFor(String candidate, Fixture f) => candidate == 'git2dart'
    ? Git2dartSyncRepo(gitDir: f.gitDir, workTree: f.vault)
    : GitDartSyncRepo(gitDir: f.gitDir, workTree: f.vault);

ApplyPlan planFor(String candidate, Fixture f) {
  final HistoryReader r = candidate == 'git2dart'
      ? Git2dartHistory(f.gitDir)
      : GitDartHistory.at(f.gitDir);
  try {
    final MergeInput input = buildMergeInput(
      reader: r,
      vaultId: vaultId,
      local: r.revision(branch)!,
      remote: r.revision('refs/remotes/origin/vaults/$vaultId')!,
    );
    final ApplyPlan plan = planApply(input, r);
    expect(plan.deferred, isEmpty);
    return plan;
  } finally {
    switch (r) {
      case Git2dartHistory():
        r.close();
      case GitDartHistory():
        r.close();
    }
  }
}

({SyncRunner runner, SyncRepository repo}) boot(
  String candidate,
  Fixture f, {
  FailurePoint fail = _none,
}) {
  final SyncRepository repo = repoFor(candidate, f);
  final SerializedVaultStorage storage = SerializedVaultStorage(
    LocalVaultStorage(f.vault),
  );
  return (
    runner: SyncRunner(
      storage: storage,
      repo: repo,
      records: SyncRecordStore(Directory(f.recordDir)),
      hooks: PlumoSyncHooks(
        storage: storage,
        journals: FileLinkUpdateJournals(Directory(f.journalsDir)),
        offers: FileLinkOfferStore(Directory(f.offersDir)),
        vault: plumoVault,
      ),
      fail: fail,
    ),
    repo: repo,
  );
}

void _none(String _) {}

FailurePoint crashAt(String point) => (String here) {
  if (here == point) {
    throw SimulatedCrash(here);
  }
};

Future<SyncResult> run(SyncRunner runner, Fixture f, ApplyPlan plan) =>
    runner.run(
      syncId: 's1',
      branch: branch,
      local: f.local,
      remote: f.remote,
      plan: plan,
    );

/// Writes a link-update journal as Plumo's own store does.
Future<void> addJournal(Fixture f, JournalStatus status) =>
    FileLinkUpdateJournals(Directory(f.journalsDir)).save(
      LinkUpdateJournal(
        id: '20261122-000000-aaaa',
        vault: plumoVault,
        created: DateTime.utc(2026, 11, 22),
        description: 'Rename "X" to "Y"',
        status: status,
        entries: const <JournalEntry>[],
      ),
    );

void addUnreadableJournal(Fixture f) {
  final Directory d = Directory(p.join(f.journalsDir, plumoVault))
    ..createSync(recursive: true);
  File(p.join(d.path, '20261122-000000-bbbb.json')).writeAsStringSync('{"tru');
}

void removeJournals(Fixture f) =>
    Directory(f.journalsDir).deleteSync(recursive: true);

/// The expected report: the Plan offer is still pending with B's two
/// links; the Keep offer is no longer offered, because B fixed its link.
void expectReport(OfferReport report) {
  expect(report.length, 2);
  expect(report.values.where((String v) => v.startsWith('pending: ')), <String>[
    'pending: Rename "Plan" to "Roadmap": 2 links in 1 notes',
  ]);
  expect(
    report.values.where((String v) => v.startsWith('no longer offered')),
    <String>[
      'no longer offered, no broken links left (was: Rename "Keep" to "Kept")',
    ],
  );
}

Future<List<String>> storedOffers(Fixture f) async => <String>[
  for (final PendingRelocation r in (await FileLinkOfferStore(
    Directory(f.offersDir),
  ).load(plumoVault)).pending)
    r.relocation.description,
];

void main() {
  setUp(() => s = Sandbox());
  tearDown(() => s.dispose());

  for (final String candidate in <String>['git2dart', 'git_dart']) {
    group('$candidate: relocation offers', () {
      test('recounted after a sync, every offer reported', () async {
        final Fixture f = await setUpFixture();
        final ApplyPlan plan = planFor(candidate, f);
        final b = boot(candidate, f);
        final SyncResult r = await run(b.runner, f, plan);
        b.repo.close();
        // ignore: avoid_print
        print('PLUMO_M5_STATE $candidate sync: $r');
        expect(r, isA<SyncCompleted>());
        expectReport((r as SyncCompleted).offers);
        expect(
          SyncRecordStore(Directory(f.recordDir)).loadReport()!.offers,
          r.offers,
        );
        // Plumo keeps a relocation that breaks no link while an earlier one is
        // still pending (ADR-011, section 8): it is not offered, but stays.
        expect(await storedOffers(f), <String>[
          'Rename "Plan" to "Roadmap"',
          'Rename "Keep" to "Kept"',
        ]);
      });

      for (final String point in <String>[
        'applying:1',
        'advanced',
        'recounted',
      ]) {
        test(
          'crash at "$point": recovery recounts, and again finds nothing',
          () async {
            final Fixture f = await setUpFixture();
            final ApplyPlan plan = planFor(candidate, f);
            final b = boot(candidate, f, fail: crashAt(point));
            await expectLater(
              run(b.runner, f, plan),
              throwsA(isA<SimulatedCrash>()),
            );
            b.repo.close();
            final after = boot(candidate, f);
            final SyncResult first = await after.runner.recover();
            final SyncResult second = await after.runner.recover();
            after.repo.close();
            // ignore: avoid_print
            print('PLUMO_M5_STATE $candidate crash at "$point": $first');
            expect(first, isA<SyncCompleted>());
            expectReport((first as SyncCompleted).offers);
            expect(second, isA<NothingToRecover>());
            expect(await storedOffers(f), <String>[
              'Rename "Plan" to "Roadmap"',
              'Rename "Keep" to "Kept"',
            ]);
            expect(lines(f.g(<String>['status', '--porcelain'])), isEmpty);
          },
        );
      }
    });

    group('$candidate: link-update journals', () {
      test(
        'an interrupted link update blocks the sync before any change',
        () async {
          final Fixture f = await setUpFixture();
          final ApplyPlan plan = planFor(candidate, f);
          await addJournal(f, JournalStatus.applying);
          final Map<String, String> before = f.snapshot();
          final String head = f.local;
          final b = boot(candidate, f);
          final SyncResult r = await run(b.runner, f, plan);
          b.repo.close();
          // ignore: avoid_print
          print('PLUMO_M5_STATE $candidate interrupted journal: $r');
          expect(r, isA<SyncNotStarted>());
          expect((r as SyncNotStarted).reason, contains('interrupted'));
          expect(f.snapshot(), before);
          expect(f.local, head);
          expect(lines(f.g(<String>['status', '--porcelain'])), isEmpty);
          expect(
            File(p.join(f.recordDir, 'record.json')).existsSync(),
            isFalse,
          );
        },
      );

      test('an unreadable journal blocks the sync: state uncertain', () async {
        final Fixture f = await setUpFixture();
        final ApplyPlan plan = planFor(candidate, f);
        addUnreadableJournal(f);
        final Map<String, String> before = f.snapshot();
        final b = boot(candidate, f);
        final SyncResult r = await run(b.runner, f, plan);
        b.repo.close();
        expect(r, isA<SyncNotStarted>());
        expect((r as SyncNotStarted).reason, contains('cannot be read'));
        expect(f.snapshot(), before);
      });

      test(
        'a finished update waiting to be dismissed does not block',
        () async {
          final Fixture f = await setUpFixture();
          final ApplyPlan plan = planFor(candidate, f);
          await addJournal(f, JournalStatus.applied);
          final b = boot(candidate, f);
          final SyncResult r = await run(b.runner, f, plan);
          b.repo.close();
          expect(r, isA<SyncCompleted>());
        },
      );

      test('a link update starting after the first look is caught inside the '
          'exclusive step', () async {
        final Fixture f = await setUpFixture();
        final ApplyPlan plan = planFor(candidate, f);
        final Map<String, String> before = f.snapshot();
        final String head = f.local;
        // Between the first look and the apply step, a link update begins.
        final b = boot(
          candidate,
          f,
          fail: (String point) {
            if (point == 'prepared') {
              final Directory d = Directory(p.join(f.journalsDir, plumoVault))
                ..createSync(recursive: true);
              File(p.join(d.path, '20261122-000000-cccc.json'))
                  .writeAsStringSync(
                    LinkUpdateJournal(
                      id: '20261122-000000-cccc',
                      vault: plumoVault,
                      created: DateTime.utc(2026, 11, 22),
                      description: 'Rename "X" to "Y"',
                      status: JournalStatus.applying,
                      entries: const <JournalEntry>[],
                    ).encode(),
                  );
            }
          },
        );
        final SyncResult r = await run(b.runner, f, plan);
        b.repo.close();
        expect(r, isA<SyncNotStarted>());
        expect(f.snapshot(), before);
        expect(f.local, head);
        expect(File(p.join(f.recordDir, 'record.json')).existsSync(), isFalse);
      });

      test(
        'a link update between apply and commit is never committed',
        () async {
          final Fixture f = await setUpFixture();
          final ApplyPlan plan = planFor(candidate, f);
          final String head = f.local;
          // After sync applied its files, a link update starts and rewrites
          // one of them.
          final b = boot(
            candidate,
            f,
            fail: (String point) {
              if (point == 'applied') {
                final Directory d = Directory(p.join(f.journalsDir, plumoVault))
                  ..createSync(recursive: true);
                File(p.join(d.path, '20261122-000000-dddd.json'))
                    .writeAsStringSync(
                      LinkUpdateJournal(
                        id: '20261122-000000-dddd',
                        vault: plumoVault,
                        created: DateTime.utc(2026, 11, 22),
                        description: 'Rename "Plan" to "Roadmap"',
                        status: JournalStatus.applying,
                        entries: const <JournalEntry>[],
                      ).encode(),
                    );
                write(
                  f.vault,
                  'Index.md',
                  'See [[Roadmap]].\nAnd [[Plan]] again.\n',
                );
              }
            },
          );
          final SyncResult r = await run(b.runner, f, plan);
          b.repo.close();
          // ignore: avoid_print
          print(
            'PLUMO_M5_STATE $candidate update between apply and commit: $r',
          );
          expect(r, isA<SyncWaiting>());
          expect(f.local, head);
          expect(
            f.g(<String>[
              'for-each-ref',
              '--format=%(refname)',
              'refs/plumo/',
            ]).trim(),
            isEmpty,
          );
          // Recovery waits while the journal is unfinished.
          final waiting = boot(candidate, f);
          expect(await waiting.runner.recover(), isA<SyncWaiting>());
          waiting.repo.close();
          // The link update finishes; the note it rewrote is now neither the
          // original nor the incoming version, so sync blocks on it and
          // rolls back the rest, keeping the link update's result.
          removeJournals(f);
          final after = boot(candidate, f);
          final SyncResult rec = await after.runner.recover();
          after.repo.close();
          // ignore: avoid_print
          print(
            'PLUMO_M5_STATE $candidate after the link update finished: $rec',
          );
          expect(rec, isA<SyncBlocked>());
          expect((rec as SyncBlocked).paths, <String>['Index.md']);
          expect(
            read(f.vault, 'Index.md'),
            'See [[Roadmap]].\nAnd [[Plan]] again.\n',
          );
          expect(read(f.vault, 'Links.md'), 'See [[Keep]].\n');
          expect(f.local, head);
          expect(lines(f.g(<String>['status', '--porcelain'])), <String>[
            ' M Index.md',
          ]);
        },
      );

      test(
        'recovery waits for an unfinished journal, then completes',
        () async {
          final Fixture f = await setUpFixture();
          final ApplyPlan plan = planFor(candidate, f);
          final b = boot(candidate, f, fail: crashAt('applying:0'));
          await expectLater(
            run(b.runner, f, plan),
            throwsA(isA<SimulatedCrash>()),
          );
          b.repo.close();
          await addJournal(f, JournalStatus.undoing);
          final Map<String, String> during = f.snapshot();
          final waiting = boot(candidate, f);
          final SyncResult w = await waiting.runner.recover();
          waiting.repo.close();
          expect(w, isA<SyncWaiting>());
          expect(f.snapshot(), during);
          removeJournals(f);
          final after = boot(candidate, f);
          final SyncResult r = await after.runner.recover();
          after.repo.close();
          expect(r, isA<SyncCompleted>());
          expectReport((r as SyncCompleted).offers);
        },
      );
    });
  }
}
