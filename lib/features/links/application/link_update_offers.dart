import 'dart:async';
import 'dart:math';

import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import 'link_offer_store.dart';
import 'link_update_plan.dart';
import 'link_updater.dart';
import 'relocated_links.dart';
import 'vault_scanner.dart';

/// The renames and moves of one vault whose links wait for the user
/// (ADR-011, section 8), kept across restarts.
///
/// Correctness comes before speed here: the vault's notes are listed from
/// its folders, and every note's current contents are read, so a link
/// saved a moment ago counts even while the index has not seen it. The
/// reading runs on [VaultScanner], a background isolate in the app.
///
/// A rename or move is made only once its offer is saved, so a decision
/// is never lost when the app closes (owner, 2026-11-21).
class LinkUpdateOffers {
  LinkUpdateOffers({
    required this._scanner,
    required this._updater,
    required this._vault,
    this._store,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final VaultScanner _scanner;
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
  /// move: records the vault's notes as its folders list them (on the
  /// scanner, while the step holds the write queue, so no write of the app
  /// comes in between), and saves the relocation, so that neither a stale
  /// index nor closing the app loses it. Returns what to pass to [moved]
  /// or [abandon].
  ///
  /// Throws [OfferSaveFailed] when the relocation cannot be saved; then the
  /// move must not be made.
  Future<PendingRelocation?> capture(VaultPath from, VaultPath to) async {
    PendingRelocation pending;
    try {
      final List<VaultPath> notes = await _scanner.listNotes();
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
    try {
      await _saveOrThrow();
    } on OfferSaveFailed {
      _pending.remove(pending);
      rethrow;
    }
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

  /// Counts every pending relocation's links again from the files as they
  /// are now, after sync changed them (doc 18, step 9). Safe to repeat;
  /// completes once all are counted. Sync's own renames create no offer.
  Future<void> recount() async {
    await _work;
    for (final PendingRelocation pending in List<PendingRelocation>.of(
      _pending,
    )) {
      _count(pending);
    }
    await _work;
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
    final List<VaultPath> now = (await _scanner.listNotes())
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
        later: _following(later),
      ),
      planner: _scanner.planNotes,
    );
  }

  void _count(PendingRelocation pending) {
    _work = _work.then((_) async {
      if (pending.notChecked case final String reason) {
        _offers[pending.id] = LinksNotChecked(pending, reason);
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
        );
      } on StorageFailure catch (failure) {
        _offers[pending.id] = LinksNotChecked(pending, failure.message);
      } on Object catch (error) {
        // Shown, never hidden, and later offers still come.
        _offers[pending.id] = LinksNotChecked(
          pending,
          'Something went wrong: $error',
        );
      }
      _changed();
    });
  }

  /// Saves the pending relocations after one was forgotten. A failure
  /// leaves more saved than is pending, which is the safe side: what
  /// reappears after a restart is counted again and dropped if done.
  Future<void> _save() async {
    try {
      await _saveOrThrow();
    } on OfferSaveFailed {
      // See above.
    }
  }

  Future<void> _saveOrThrow() async {
    final LinkOfferStore? store = _store;
    if (store == null) {
      return;
    }
    await store.save(_vault, <PendingRelocation>[
      for (final PendingRelocation p in _pending)
        if (p.relocation.from != VaultPath.root) p,
    ]);
  }

  String _newId() {
    final String time = _now().toUtc().toIso8601String().replaceAll(
      RegExp('[-:.]'),
      '',
    );
    return '$time-${_random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0')}';
  }
}

/// Follows a note through [later] renames and moves, in order. Built here,
/// outside any instance, because the planning function it is part of is
/// sent to the scanner's isolate.
VaultPath Function(VaultPath note) _following(List<Relocation> later) =>
    (VaultPath note) =>
        later.fold(note, (VaultPath at, Relocation next) => next.after(at));
