import 'package:plumo/features/links/application/link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';

/// Journals in memory, stored in their encoded form so that reading one
/// back goes through the same checks as a file. For widget tests, where
/// real file I/O cannot run.
final class MemoryLinkUpdateJournals implements LinkUpdateJournals {
  /// Stored journals by vault, then id.
  final Map<String, Map<String, String>> stored =
      <String, Map<String, String>>{};

  @override
  Future<List<StoredJournal>> list(String vault) async {
    final Map<String, String> journals = stored[vault] ?? <String, String>{};
    final List<String> ids = journals.keys.toList()..sort();
    return <StoredJournal>[
      for (final String id in ids) _read(id, journals[id]!),
    ];
  }

  StoredJournal _read(String id, String text) {
    try {
      return ReadableJournal(LinkUpdateJournal.decode(text));
    } on JournalUnreadable catch (error) {
      return UnreadableJournal(id, 'It cannot be read: ${error.reason}.');
    }
  }

  @override
  Future<void> save(LinkUpdateJournal journal) async {
    (stored[journal.vault] ??= <String, String>{})[journal.id] = journal
        .encode();
  }

  @override
  Future<void> delete(String vault, String id) async {
    stored[vault]?.remove(id);
  }

  /// Quarantined records by vault, then id, exactly as they were stored.
  final Map<String, Map<String, String>> quarantined =
      <String, Map<String, String>>{};

  @override
  Future<String> quarantine(String vault, String id) async {
    final String? text = stored[vault]?.remove(id);
    if (text != null) {
      (quarantined[vault] ??= <String, String>{})[id] = text;
    }
    return 'quarantine/$vault/$id';
  }
}
