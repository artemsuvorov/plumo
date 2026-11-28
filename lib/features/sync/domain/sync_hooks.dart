/// How a sync step reaches Plumo's own state (doc 18, "Offers, journals,
/// and the report"): link-update journals (ADR-013), relocation offers
/// (ADR-011, section 8), and open notes.
library;

abstract interface class SyncHooks {
  /// Why sync must not change anything now, or null: an unfinished or
  /// unreadable link-update journal. Called before the record and inside
  /// each exclusive step. Fails safe: when it cannot tell, it gives a
  /// reason.
  Future<String?> blocker();

  /// Saves every open note with unsaved edits, before the snapshot.
  Future<void> saveOpenNotes();

  /// Sync wrote or deleted [paths], vault-relative with `/`: open notes
  /// among them look at their files again (doc 16, "Editing during sync").
  Future<void> filesChanged(List<String> paths);

  /// The relocation offers pending now, read without counting: ID to how
  /// each stands.
  Future<Map<String, String>> pendingOffers();

  /// Counts the pending offers again from the current files. Safe to
  /// repeat. An incoming rename creates no offer (M6, decision 3).
  Future<Map<String, String>> recountOffers();
}
