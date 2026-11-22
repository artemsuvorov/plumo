// M5 slice 7: SyncHooks over Plumo's own link-update journals (ADR-013) and
// relocation offers (ADR-011, section 8), with Plumo's real stores and
// NoteService. Nothing here depends on the sync provider.

import 'package:plumo/features/links/application/link_offer_store.dart';
import 'package:plumo/features/links/application/link_update_journals.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';

import 'sync_recovery.dart';

final class PlumoSyncHooks implements SyncHooks {
  PlumoSyncHooks({
    required this.storage,
    required this.journals,
    required this.offers,
    required this.vault,
  });

  final SerializedVaultStorage storage;
  final LinkUpdateJournals journals;
  final LinkOfferStore offers;
  final String vault;

  /// An interrupted link update (still applying or undoing) or a journal
  /// that cannot be read blocks the sync, as does not being able to look.
  /// A finished update that is only waiting to be dismissed does not:
  /// ADR-013's undo checks every note's bytes before restoring it.
  @override
  Future<String?> blocker() async {
    final List<StoredJournal> found;
    try {
      found = await journals.list(vault);
    } on Object catch (error) {
      return 'Link updates could not be checked ($error).';
    }
    for (final StoredJournal j in found) {
      switch (j) {
        case UnreadableJournal(:final String reason):
          return 'A link update record cannot be read ($reason). Open the '
              'vault and deal with it first.';
        case ReadableJournal(:final journal) when journal.status.interrupted:
          return 'A link update was interrupted (${journal.description}). '
              'Open the vault and finish or undo it first.';
        case ReadableJournal():
          break;
      }
    }
    return null;
  }

  /// The pending relocations as stored, without counting anything, so
  /// taking the list changes nothing.
  @override
  Future<Map<String, String>> pendingOffers() async {
    final LoadedRelocations loaded = await offers.load(vault);
    return <String, String>{
      for (final PendingRelocation r in loaded.pending)
        r.id: r.relocation.description,
    };
  }

  /// The offers as the next start counts them, from the current files.
  @override
  Future<Map<String, String>> recountOffers() async {
    final NoteService notes = NoteService(
      storage,
      linkJournals: journals,
      vault: vault,
      linkOffers: offers,
    );
    await notes.loadLinkOffers();
    await notes.linkOffersReady();
    return <String, String>{
      for (final LinkUpdateOffer o in notes.linkOffers)
        o.pending.id: switch (o) {
          LinksToUpdate(
            :final int links,
            :final int notes,
            :final int leftOut,
          ) =>
            '${o.relocation.description}: $links links in $notes notes'
                '${leftOut == 0 ? '' : ', $leftOut left out'}',
          LinksNotChecked(:final String reason) =>
            '${o.relocation.description}: not checked ($reason)',
        },
    };
  }
}
