// M5 slice 8: the child side of the real process-termination tests. The
// release executable runs one sync step (`kill-sync`) or one recovery
// (`kill-recover`) on a fixture the test prepared, and, on reaching the
// named failure point, writes a marker and blocks, so that the test can
// kill the whole process there (TerminateProcess on Windows): no unwinding,
// no finally blocks, no flushing beyond what was already done.

import 'dart:convert';
import 'dart:io';

import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:path/path.dart' as p;

import 'history_readers.dart';
import 'merge_inputs.dart';
import 'plumo_sync_hooks.dart';
import 'sync_apply.dart';
import 'sync_recovery.dart';
import 'sync_repositories.dart';

/// Runs the child as described by the JSON file at PLUMO_M5_KILL_CONFIG:
/// `{mode, candidate, gitDir, vault, support, branch, remoteRef, point,
/// marker}`.
Future<void> runKillChild() async {
  final Map<String, Object?> c = jsonDecode(
    File(Platform.environment['PLUMO_M5_KILL_CONFIG']!).readAsStringSync(),
  ) as Map<String, Object?>;
  final String mode = c['mode']! as String;
  final String candidate = c['candidate']! as String;
  final String gitDir = c['gitDir']! as String;
  final String vault = c['vault']! as String;
  final String support = c['support']! as String;
  final String branch = c['branch']! as String;
  final String point = c['point']! as String;
  final File marker = File(c['marker']! as String);

  final SyncRepository repo = candidate == 'git2dart'
      ? Git2dartSyncRepo(gitDir: gitDir, workTree: vault)
      : GitDartSyncRepo(gitDir: gitDir, workTree: vault);
  final SerializedVaultStorage storage = SerializedVaultStorage(
    LocalVaultStorage(vault),
  );
  final SyncRunner runner = SyncRunner(
    storage: storage,
    repo: repo,
    records: SyncRecordStore(Directory(p.join(support, 'sync', 'b1.record'))),
    hooks: PlumoSyncHooks(
      storage: storage,
      journals: FileLinkUpdateJournals(
        Directory(p.join(support, 'link_updates')),
      ),
      offers: FileLinkOfferStore(Directory(p.join(support, 'link_offers'))),
      vault: 'v1',
    ),
    fail: (String here) {
      if (here == point) {
        marker.writeAsStringSync('reached $here', flush: true);
        // Block here until the test kills the process.
        sleep(const Duration(hours: 1));
      }
    },
  );
  SyncResult result;
  if (mode == 'kill-sync') {
    final HistoryReader r = candidate == 'git2dart'
        ? Git2dartHistory(gitDir)
        : GitDartHistory.at(gitDir);
    final MergeInput input = buildMergeInput(
      reader: r,
      vaultId: 'v7k2m9q4x1c8d5f3',
      local: r.revision(branch)!,
      remote: r.revision(c['remoteRef']! as String)!,
    );
    final ApplyPlan plan = planApply(input, r);
    switch (r) {
      case Git2dartHistory():
        r.close();
      case GitDartHistory():
        r.close();
    }
    result = await runner.run(
      syncId: 's1',
      branch: branch,
      local: input.local.id,
      remote: input.remote.id,
      plan: plan,
    );
  } else {
    result = await runner.recover();
  }
  marker.writeAsStringSync('finished $result', flush: true);
  repo.close();
  exit(0);
}
