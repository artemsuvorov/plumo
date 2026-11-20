import 'dart:async';
import 'dart:math';

import '../../search/application/note_catalog.dart';
import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import 'link_offer_store.dart';
import 'link_update_plan.dart';
import 'link_updater.dart';
import 'relocated_links.dart';

/// The renames and moves of one vault whose links wait for the user
/// (ADR-011, section 8), kept across restarts.
///
/// Correctness comes before speed here: the vault's notes are listed from
/// its folders, and every note's current contents are read, so a link
/// saved a moment ago counts even while the index has not seen it.
class LinkUpdateOffers {
  LinkUpdateOffers({
    required this._storage,
    required this._updater,
    required this._vault,
    this._store,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final SerializedVaultStorage _storage;
  final LinkUpdater _updater;
  final String _vault;
  final LinkOfferStore? _store;
  final DateTime Function() _now;
  static final Random _random = Random.secure();

  /// Every pending relocation, in the order they were made; what is saved.
  final List<PendingRelocation> _pending = <PendingRelocation>[];

  /// What is shown for them, by id, once known.
  final Map<String, LinkUpdateOffer> _offers = <String, LinkUpdateOffer>{};

  /// Relocations that broke no link. They are kept, not shown, while an
  /// earlier one is pending, because the links that one offers may have to
  /// follow its notes through them.
  final Set<String> _quiet = <String>{};
  final StreamController<void> _changes = StreamController<void>.broadcast();
  Future<void> _work = Future<void>.value();
  String? _notSaved;

  /// The offers to show, oldest first.
  List<LinkUpdateOffer> get offers => <LinkUpdateOffer>[
    for (final PendingRelocation p in _pending) ?_offers[p.id],
  ];

  Stream<void> get changes => _changes.stream;

  /// Completes once every offer made so far is known.
  Future<void> ready() => _work;

  void _changed() => _changes.add(null);

  /// Reads the relocations saved before the app last closed, and counts
  /// their links again from the current files.
  Future<void> load() async {
    final LinkOfferStore? store = _store;
    if (store == null) {
      return;
    }
    final LoadedRelocations loaded = await store.load(_vault);
    if (loaded.problem case final String problem) {
      final PendingRelocation unreadable = PendingRelocation(
        id: _newId(),
        created: _now(),
        relocation: Relocation(
          from: VaultPath.root,
          to: VaultPath.root,
          notesBefore: const <VaultPath>[],
        ),
        notChecked: problem,
      );
      // Shown, not saved: the record itself was kept aside.
      _pending.add(unreadable);
      _offers[unreadable.id] = LinksNotChecked(unreadable, problem);
    }
    for (final PendingRelocation pending in loaded.pending) {
      _pending.add(pending);
      _count(pending);
    }
    _changed();
  }

  /// Inside the exclusive step that moves [from] to [to], before the
  /// move: records the vault's notes as its folders list them, and saves
  /// the relocation, so that neither a stale index nor closing the app
  /// loses it. Returns what to pass to [moved] or [abandon].
  Future<PendingRelocation?> capture(
    VaultStorage inner,
    VaultPath from,
    VaultPath to,
  ) async {
    PendingRelocation pending;
    try {
      final List<VaultPath> notes = await listNotes(inner);
      if (!notes.any((VaultPath note) => note.isWithin(from))) {
        return null;
      }
      pending = PendingRelocation(
        id: _newId(),
        created: _now(),
        relocation: Relocation(from: from, to: to, notesBefore: notes),
      );
    } on StorageFailure catch (failure) {
      pending = PendingRelocation(
        id: _newId(),
        created: _now(),
        relocation: Relocation(
          from: from,
          to: to,
          notesBefore: const <VaultPath>[],
        ),
        notChecked: failure.message,
      );
    }
    _pending.add(pending);
    await _save();
    return pending;
  }

  /// The move [pending] was captured for did not happen.
  Future<void> abandon(PendingRelocation? pending) async {
    if (pending != null && _pending.remove(pending)) {
      await _save();
    }
  }

  /// The move [pending] was captured for succeeded: counts its links and
  /// offers them, or forgets it when it broke none.
  void moved(PendingRelocation? pending) {
    if (pending != null) {
      _count(pending);
    }
  }

  /// Leave, or done: forgets [offer] and its saved relocation.
  Future<void> dismiss(LinkUpdateOffer offer) async {
    _offers.remove(offer.pending.id);
    if (_pending.remove(offer.pending)) {
      _pruneQuiet();
      await _save();
    }
    _changed();
  }

  /// Forgets the quiet relocations that no earlier pending one needs.
  void _pruneQuiet() {
    while (_pending.isNotEmpty && _quiet.remove(_pending.first.id)) {
      _pending.removeAt(0);
    }
  }

  /// The update of the links [relocation] broke, planned from the files as
  /// they are now (ADR-011, section 8): every note is listed from the
  /// folders and read, so nothing depends on the index. Writes nothing
  /// but the saves of open notes.
  Future<LinkUpdatePlan> plan(Relocation relocation) async {
    final List<VaultPath> now = (await listNotes(_storage))
      ..sort((VaultPath a, VaultPath b) => '$a'.compareTo('$b'));
    // Renames and moves made after this one and still pending: a note it
    // moved may have moved again, and its links should follow it there.
    final int index = _pending.indexWhere(
      (PendingRelocation p) => identical(p.relocation, relocation),
    );
    final List<Relocation> later = <Relocation>[
      if (index >= 0)
        for (final PendingRelocation p in _pending.skip(index + 1))
          if (p.notChecked == null) p.relocation,
    ];
    return _updater.plan(
      description: relocation.description,
      notes: now,
      newTargetOf: relocatedTargets(
        relocation,
        notesNow: now,
        later: (VaultPath note) =>
            later.fold(note, (VaultPath at, Relocation next) => next.after(at)),
      ),
    );
  }

  void _count(PendingRelocation pending) {
    _work = _work.then((_) async {
      if (pending.notChecked case final String reason) {
        _offers[pending.id] = LinksNotChecked(
          pending,
          reason,
          notSaved: _notSaved,
        );
        _changed();
        return;
      }
      try {
        final LinkUpdatePlan plan = await this.plan(pending.relocation);
        if (plan.notes.isEmpty && plan.excluded.isEmpty) {
          _offers.remove(pending.id);
          _quiet.add(pending.id);
          _pruneQuiet();
          await _save();
          _changed();
          return;
        }
        _quiet.remove(pending.id);
        _offers[pending.id] = LinksToUpdate(
          pending,
          links: plan.linkCount,
          notes: plan.notes.length,
          leftOut: plan.excluded.length,
          notSaved: _notSaved,
        );
      } on StorageFailure catch (failure) {
        _offers[pending.id] = LinksNotChecked(
          pending,
          failure.message,
          notSaved: _notSaved,
        );
      } on Object catch (error) {
        // Shown, never hidden, and later offers still come.
        _offers[pending.id] = LinksNotChecked(
          pending,
          'Something went wrong: $error',
          notSaved: _notSaved,
        );
      }
      _changed();
    });
  }

  /// Saves the pending relocations; a failure is shown on the offers, which
  /// then last until the app closes.
  Future<void> _save() async {
    final LinkOfferStore? store = _store;
    if (store == null) {
      return;
    }
    try {
      await store.save(_vault, <PendingRelocation>[
        for (final PendingRelocation p in _pending)
          if (p.relocation.from != VaultPath.root) p,
      ]);
      _notSaved = null;
    } on OfferSaveFailed catch (failure) {
      _notSaved =
          '${failure.message} Until it is, these offers last only '
          'until Plumo closes.';
    }
  }

  String _newId() {
    final String time = _now().toUtc().toIso8601String().replaceAll(
      RegExp('[-:.]'),
      '',
    );
    return '$time-${_random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0')}';
  }
}
