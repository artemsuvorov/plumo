// M5 slice 6: working-tree ownership. Merged and downloaded note contents
// reach the vault only through Plumo's SerializedVaultStorage, in one
// exclusive step, with atomic writes; the commit is then built from the
// bytes Plumo wrote. Git never checks note files out (M5 constraint 4).
//
// Spike code: the shapes are proposals for M6, not Plumo's API.

import 'dart:typed_data';

import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import 'merge_inputs.dart';

/// One change to the working tree, with the state the file must be in
/// before it: [expected] null means the path must not exist.
sealed class FileAction {
  const FileAction(this.path, this.expected);
  final String path;
  final Uint8List? expected;
}

final class WriteFile extends FileAction {
  const WriteFile(super.path, super.expected, this.bytes);
  final Uint8List bytes;
  @override
  String toString() => 'write $path';
}

final class DeleteFile extends FileAction {
  const DeleteFile(super.path, Uint8List super.expected);
  @override
  String toString() => 'delete $path';
}

final class MoveFile extends FileAction {
  const MoveFile(super.path, Uint8List super.expected, this.to, this.bytes);
  final String to;

  /// The content at [to] afterwards (a rename may also change it).
  final Uint8List bytes;
  @override
  String toString() => 'move $path -> $to';
}

final class ApplyPlan {
  ApplyPlan(this.actions, this.deferred);

  /// Changes that only the other device made: safe to apply.
  final List<FileAction> actions;

  /// Notes that need the MergeEngine or the user (conflicts, slice 5).
  final List<FileInput> deferred;

  /// Paths the commit must take from the working tree.
  Set<String> get touched => <String>{
    for (final FileAction a in actions) ...<String>[
      a.path,
      if (a is MoveFile) a.to,
    ],
  };
}

/// What applying the other device's one-sided changes needs. Conflicts are
/// deferred; this slice applies no merge rule.
ApplyPlan planApply(MergeInput input, HistoryReader reader) {
  final List<FileAction> actions = <FileAction>[];
  final List<FileInput> deferred = <FileInput>[];
  for (final FileInput f in input.files) {
    switch (f.kind) {
      case MergeCase.localOnly || MergeCase.identical:
        break;
      case MergeCase.remoteOnly:
        final SideChange r = f.remote;
        final Uint8List? base = f.baseBlob == null
            ? null
            : reader.blob(f.baseBlob!);
        switch (r.op!) {
          case ChangeOp.added:
            actions.add(WriteFile(r.path!, null, reader.blob(r.blob!)));
          case ChangeOp.modified:
            actions.add(WriteFile(r.path!, base, reader.blob(r.blob!)));
          case ChangeOp.deleted:
            actions.add(DeleteFile(f.basePath!, base!));
          case ChangeOp.renamed:
            actions.add(
              MoveFile(f.basePath!, base!, r.path!, reader.blob(r.blob!)),
            );
        }
      default:
        deferred.add(f);
    }
  }
  return ApplyPlan(actions, deferred);
}

sealed class ApplyOutcome {
  const ApplyOutcome();
}

final class Applied extends ApplyOutcome {
  const Applied(this.actions);
  final List<FileAction> actions;
}

/// A file was not in the expected state: something (an autosave, another
/// program) changed it after the merge input was read. Nothing was
/// written; the next sync starts from the new state.
final class NotApplied extends ApplyOutcome {
  const NotApplied(this.path, this.reason);
  final String path;
  final String reason;
  @override
  String toString() => 'not applied: $path ($reason)';
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// Applies [plan] in one exclusive step of Plumo's storage: every
/// expectation is checked first, and only if all hold is anything
/// written. Plumo's own saves cannot interleave (they use the same write
/// queue); a save that happened before is seen as a changed expectation.
/// Every write is atomic and reported on [SerializedVaultStorage.changes].
Future<ApplyOutcome> applyThroughPlumo(
  SerializedVaultStorage storage,
  ApplyPlan plan,
) {
  return storage.barrier<ApplyOutcome>((VaultStorage s) async {
    for (final FileAction a in plan.actions) {
      final VaultPath path = VaultPath.parse(a.path);
      final VaultEntry? entry = await s.stat(path);
      if (a.expected == null) {
        if (entry != null) {
          return NotApplied(a.path, 'exists already');
        }
      } else if (entry == null) {
        return NotApplied(a.path, 'missing');
      } else if (!_same(await s.readBytes(path), a.expected!)) {
        return NotApplied(a.path, 'changed since the merge input was read');
      }
      if (a is MoveFile && await s.stat(VaultPath.parse(a.to)) != null) {
        return NotApplied(a.to, 'destination exists');
      }
    }
    Future<void> folders(VaultPath file) async {
      VaultPath dir = VaultPath.root;
      for (final String seg in file.parent.segments) {
        dir = dir.child(seg);
        if (await s.stat(dir) == null) {
          await s.createDirectory(dir);
        }
      }
    }

    for (final FileAction a in plan.actions) {
      final VaultPath path = VaultPath.parse(a.path);
      switch (a) {
        case WriteFile(:final Uint8List bytes):
          await folders(path);
          await s.writeBytes(path, bytes);
        case DeleteFile():
          await s.delete(path);
        case MoveFile(:final String to, :final Uint8List bytes):
          final VaultPath dest = VaultPath.parse(to);
          await folders(dest);
          await s.move(path, dest);
          if (!_same(await s.readBytes(dest), bytes)) {
            await s.writeBytes(dest, bytes);
          }
      }
    }
    return Applied(plan.actions);
  });
}

/// Builds the merge commit from the working tree as Plumo left it: the
/// [touched] paths are staged from disk (added, updated, or removed), the
/// tree is written, and a commit with both parents moves the branch. No
/// checkout. Implemented per candidate.
abstract interface class MergeCommitter {
  String get name;

  /// Returns the new commit's tree ID.
  String commitMerge({
    required Set<String> touched,
    required Revision local,
    required Revision remote,
    required String message,
  });

  void close();
}
