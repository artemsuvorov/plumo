import '../domain/link_update.dart';

/// A stored journal as found: readable, or not (ADR-013, section 7).
sealed class StoredJournal {
  const StoredJournal(this.id);

  /// The update id, from the file name.
  final String id;
}

final class ReadableJournal extends StoredJournal {
  ReadableJournal(this.journal) : super(journal.id);

  final LinkUpdateJournal journal;
}

/// A journal that cannot be used. It is never acted on and is kept until
/// the user dismisses it.
final class UnreadableJournal extends StoredJournal {
  const UnreadableJournal(super.id, this.reason);

  /// Can be shown as it is.
  final String reason;
}

/// Where the link-update journals of the app's vaults are kept: app
/// support storage, never a vault (ADR-007, ADR-013).
abstract interface class LinkUpdateJournals {
  /// The journals of [vault], oldest first.
  Future<List<StoredJournal>> list(String vault);

  /// Writes [journal] atomically, replacing an earlier version of it.
  /// Throws [JournalWriteFailed] when it cannot.
  Future<void> save(LinkUpdateJournal journal);

  /// Deletes the journal [id] of [vault]; nothing happens if it is gone.
  /// Throws [JournalWriteFailed] when it cannot. Only for readable
  /// journals, whose originals the user chose to give up.
  Future<void> delete(String vault, String id);

  /// Moves the journal [id] of [vault], which cannot be read, aside with
  /// its exact bytes, where it no longer blocks anything and is never
  /// deleted by the app. Returns where it is kept. Throws
  /// [JournalWriteFailed], leaving it active, when it cannot.
  Future<String> quarantine(String vault, String id);
}

/// A journal could not be written or deleted. [message] can be shown.
final class JournalWriteFailed implements Exception {
  const JournalWriteFailed(this.message);

  final String message;

  @override
  String toString() => 'JournalWriteFailed: $message';
}
