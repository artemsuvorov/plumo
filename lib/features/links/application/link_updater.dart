import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../../../core/serial_task_queue.dart';
import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/link_update.dart';
import 'link_update_journals.dart';
import 'link_update_plan.dart';

/// Called at each step of an update, recovery, or dismissal, with a name
/// such as `journal:applying` or `note:Notes/A.md`. Tests throw from it to
/// stop the work at exactly that point, as a crash would.
typedef LinkUpdateCheckpoint = Future<void> Function(String step);

/// The notes open in the app, as a link update needs them (ADR-013,
/// section 5).
abstract interface class OpenNotes {
  /// Saves [note] if it is open. Returns null when its file holds what the
  /// user sees, or a reason to leave it out of the update.
  Future<String?> settle(VaultPath note);

  /// [note]'s file was just written by an update or an undo.
  Future<void> written(VaultPath note);
}

/// What an update, a finish, or an undo did, per note.
final class LinkUpdateReport {
  const LinkUpdateReport(this.journal, {this.recorded = true, this.problem});

  /// The update with each entry's outcome and the notes left out.
  final LinkUpdateJournal journal;

  /// False when nothing needed writing, so no journal was kept.
  final bool recorded;

  /// Set when the notes were dealt with but the journal could not record
  /// the result; the update then shows as interrupted on the next open,
  /// and finishing it changes nothing more.
  final String? problem;

  Iterable<JournalEntry> get failed =>
      journal.entries.where((JournalEntry e) => !e.outcome!.succeeded);
}

/// A journal found for a vault, with each note's state now.
final class PendingLinkUpdate {
  const PendingLinkUpdate(this.stored, this.states);

  final StoredJournal stored;

  /// Empty for an unreadable journal.
  final Map<VaultPath, NoteState> states;

  LinkUpdateJournal? get journal => switch (stored) {
    ReadableJournal(:final LinkUpdateJournal journal) => journal,
    UnreadableJournal() => null,
  };

  /// An interrupted or unreadable update: the user must decide first.
  bool get awaitsDecision => journal?.status.interrupted ?? true;

  /// Whether dismissing would discard originals the notes no longer have.
  bool get dismissDiscardsOriginals =>
      journal == null ||
      states.values.any((NoteState s) => s != NoteState.original);
}

/// A link update could not start. [message] can be shown; nothing was
/// written.
final class LinkUpdateRefused implements Exception {
  const LinkUpdateRefused(this.message);

  final String message;

  @override
  String toString() => 'LinkUpdateRefused: $message';
}

/// Plans, applies, finishes, and undoes the link updates of one vault
/// (ADR-013). One operation runs at a time.
///
/// What is written to a note is decided by its current bytes alone, in
/// one exclusive step of the vault's write queue: a note goes only from
/// the original content to the updated one or back. So every operation can
/// be stopped at any point and run again.
class LinkUpdater {
  LinkUpdater({
    required this._storage,
    required this._journals,
    required this._vault,
    this._openNotes,
    this._checkpoint,
    DateTime Function()? now,
    this._newId,
  }) : _now = now ?? DateTime.now;

  final SerializedVaultStorage _storage;
  final LinkUpdateJournals _journals;
  final String _vault;
  final OpenNotes? _openNotes;
  final LinkUpdateCheckpoint? _checkpoint;
  final DateTime Function() _now;
  final String Function()? _newId;
  final SerialTaskQueue _operations = SerialTaskQueue();
  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// Fires after an apply, finish, undo, or dismissal ran, whether or not
  /// it succeeded, so views of the journals can look again.
  Stream<void> get changes => _changes.stream;

  Future<T> _changing<T>(Future<T> Function() operation) =>
      _operations.run(operation).whenComplete(() => _changes.add(null));
  static final Random _random = Random.secure();

  Future<void> _step(String name) async {
    await _checkpoint?.call(name);
  }

  /// Plans an update of [notes]: reads each, and replaces the targets
  /// [newTargetOf] chooses. Writes nothing.
  ///
  /// Open notes are saved first, here, so the plan reads what the user
  /// sees. The notes are then read and planned by [planner]: by default
  /// here, in the app on a background isolate.
  Future<LinkUpdatePlan> plan({
    required String description,
    required Iterable<VaultPath> notes,
    required NewTargetOf newTargetOf,
    NotePlanner? planner,
  }) async {
    final List<VaultPath> all = <VaultPath>{...notes}.toList();
    final Map<VaultPath, String> notOpen = <VaultPath, String>{};
    for (final VaultPath note in all) {
      if (await _openNotes?.settle(note) case final String reason) {
        notOpen[note] = reason;
      }
    }
    final List<Object?> results =
        await (planner ??
            (List<VaultPath> notes, NewTargetOf f) async => <Object?>[
              for (final VaultPath note in notes)
                await planNoteIn(_storage, note, f),
            ])(all, newTargetOf);
    final List<PlannedNote> planned = <PlannedNote>[];
    final List<ExcludedNote> excluded = <ExcludedNote>[];
    for (final Object? result in results) {
      switch (result) {
        case final PlannedNote p when notOpen.containsKey(p.path):
          excluded.add(ExcludedNote(p.path, notOpen[p.path]!));
        case final PlannedNote p:
          planned.add(p);
        case final ExcludedNote x:
          excluded.add(x);
      }
    }
    return LinkUpdatePlan(
      description: description,
      notes: planned,
      excluded: excluded,
    );
  }

  /// The journals of this vault with each note's state now, oldest first.
  Future<List<PendingLinkUpdate>> review() => _operations.run(_review);

  Future<List<PendingLinkUpdate>> _review() async {
    final List<PendingLinkUpdate> out = <PendingLinkUpdate>[];
    for (final StoredJournal stored in await _journals.list(_vault)) {
      final Map<VaultPath, NoteState> states = <VaultPath, NoteState>{};
      if (stored case ReadableJournal(:final LinkUpdateJournal journal)) {
        for (final JournalEntry entry in journal.entries) {
          states[entry.path] = entry.stateOf(
            await _readOrNull(_storage, entry.path),
          );
        }
      }
      out.add(PendingLinkUpdate(stored, states));
    }
    return out;
  }

  /// Applies [plan] after the user confirmed its preview.
  ///
  /// Throws [LinkUpdateRefused] before writing anything when an earlier
  /// update awaits a decision or the journal cannot be saved.
  Future<LinkUpdateReport> apply(LinkUpdatePlan plan) => _changing(() async {
    await _step('apply');
    if ((await _review()).any((PendingLinkUpdate p) => p.awaitsDecision)) {
      throw const LinkUpdateRefused(
        'An earlier link update in this vault was interrupted. Finish '
        'it, undo it, or keep the notes as they are first.',
      );
    }
    final List<JournalEntry> entries = <JournalEntry>[];
    final List<ExcludedNote> excluded = <ExcludedNote>[...plan.excluded];
    for (final PlannedNote note in plan.notes) {
      final String? notOpen = await _openNotes?.settle(note.path);
      if (notOpen != null) {
        excluded.add(ExcludedNote(note.path, notOpen));
        continue;
      }
      final Uint8List? current;
      try {
        current = await _readOrNull(_storage, note.path);
      } on StorageFailure catch (failure) {
        excluded.add(ExcludedNote(note.path, failure.message));
        continue;
      }
      if (note.entry.stateOf(current) != NoteState.original) {
        excluded.add(
          ExcludedNote(
            note.path,
            current == null
                ? 'It no longer exists.'
                : 'It changed after the preview.',
          ),
        );
        continue;
      }
      entries.add(note.entry);
    }
    final LinkUpdateJournal journal = LinkUpdateJournal(
      id: _newId?.call() ?? _makeId(),
      vault: _vault,
      created: _now(),
      description: plan.description,
      status: JournalStatus.applying,
      entries: entries,
      excluded: excluded,
    );
    if (entries.isEmpty) {
      return LinkUpdateReport(journal, recorded: false);
    }
    await _step('journal:applying');
    try {
      await _journals.save(journal);
    } on JournalWriteFailed catch (failure) {
      throw LinkUpdateRefused('${failure.message} No note was changed.');
    }
    await _step('journal:applying:saved');
    return _run(journal, toward: NoteState.updated);
  });

  /// Completes an interrupted or partly failed update: every note still
  /// in its original content gets the update.
  Future<LinkUpdateReport> finish(String id) =>
      _changing(() async => _resume(id, toward: NoteState.updated));

  /// Takes an update back: every note still in its updated content gets
  /// its original content again.
  Future<LinkUpdateReport> undo(String id) =>
      _changing(() async => _resume(id, toward: NoteState.original));

  /// Forgets update [id] and the original contents it kept. A record that
  /// cannot be read is not deleted but moved aside, byte for byte; then
  /// this returns where it is kept (ADR-013, section 7).
  Future<String?> dismiss(String id) => _changing(() async {
    final StoredJournal? stored = (await _journals.list(_vault))
        .where((StoredJournal s) => s.id == id)
        .firstOrNull;
    await _step('dismiss');
    String? keptAt;
    if (stored is UnreadableJournal) {
      keptAt = await _journals.quarantine(_vault, id);
    } else if (stored != null) {
      await _journals.delete(_vault, id);
    }
    await _step('dismiss:done');
    return keptAt;
  });

  Future<LinkUpdateReport> _resume(
    String id, {
    required NoteState toward,
  }) async {
    final StoredJournal stored = (await _journals.list(_vault)).firstWhere(
      (StoredJournal s) => s.id == id,
      orElse: () => throw LinkUpdateRefused('The link update $id is gone.'),
    );
    final LinkUpdateJournal journal = switch (stored) {
      ReadableJournal(:final LinkUpdateJournal journal) => journal,
      UnreadableJournal(:final String reason) => throw LinkUpdateRefused(
        'The record of this link update is damaged, so it is not used. '
        '$reason',
      ),
    };
    final JournalStatus status = toward == NoteState.updated
        ? JournalStatus.applying
        : JournalStatus.undoing;
    await _step('journal:${status.name}');
    try {
      await _journals.save(journal.copyWith(status: status));
    } on JournalWriteFailed catch (failure) {
      throw LinkUpdateRefused('${failure.message} No note was changed.');
    }
    await _step('journal:${status.name}:saved');
    return _run(journal, toward: toward);
  }

  /// Brings every entry of [journal] to [toward] where it is safe, then
  /// records the outcomes.
  Future<LinkUpdateReport> _run(
    LinkUpdateJournal journal, {
    required NoteState toward,
  }) async {
    final List<JournalEntry> done = <JournalEntry>[];
    for (final JournalEntry entry in journal.entries) {
      await _step('note:${entry.path}');
      final (NoteOutcome, String?) outcome = await _bring(entry, toward);
      done.add(entry.withOutcome(outcome.$1, outcome.$2));
      if (outcome.$1 == NoteOutcome.updated ||
          outcome.$1 == NoteOutcome.restored) {
        await _openNotes?.written(entry.path);
      }
      await _step('note:${entry.path}:done');
    }
    final JournalStatus status = toward == NoteState.updated
        ? JournalStatus.applied
        : JournalStatus.undone;
    final LinkUpdateJournal result = journal.copyWith(
      status: status,
      entries: done,
    );
    await _step('journal:${status.name}');
    String? problem;
    try {
      await _journals.save(result);
    } on JournalWriteFailed catch (failure) {
      problem = failure.message;
    }
    await _step('journal:${status.name}:saved');
    return LinkUpdateReport(result, problem: problem);
  }

  /// Checks and writes one note in one exclusive step (ADR-013, table of
  /// section 4).
  Future<(NoteOutcome, String?)> _bring(
    JournalEntry entry,
    NoteState toward,
  ) async {
    try {
      return await _storage.barrier((VaultStorage disk) async {
        final Uint8List? current = await _readOrNull(disk, entry.path);
        final NoteState state = entry.stateOf(current);
        if (state == NoteState.missing) {
          return (NoteOutcome.missing, null);
        }
        if (state == NoteState.changedElsewhere) {
          return (NoteOutcome.changedElsewhere, null);
        }
        if (state == toward) {
          return (
            toward == NoteState.updated
                ? NoteOutcome.alreadyUpdated
                : NoteOutcome.alreadyOriginal,
            null,
          );
        }
        if (toward == NoteState.updated) {
          final Uint8List? updated = entry.updated;
          if (updated == null) {
            return (NoteOutcome.damaged, null);
          }
          await disk.writeBytes(entry.path, updated);
          return (NoteOutcome.updated, null);
        }
        await disk.writeBytes(entry.path, entry.original);
        return (NoteOutcome.restored, null);
      });
    } on StorageFailure catch (failure) {
      return (NoteOutcome.writeFailed, failure.message);
    }
  }

  static Future<Uint8List?> _readOrNull(
    VaultStorage disk,
    VaultPath path,
  ) async {
    try {
      return await disk.readBytes(path);
    } on EntryNotFound {
      return null;
    }
  }

  String _makeId() {
    final String time = _now().toUtc().toIso8601String().replaceAll(
      RegExp('[-:.]'),
      '',
    );
    final String random = _random
        .nextInt(1 << 32)
        .toRadixString(16)
        .padLeft(8, '0');
    return '$time-$random';
  }
}
