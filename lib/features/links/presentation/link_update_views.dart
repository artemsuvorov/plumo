import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../notes/application/note_service.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../application/link_update_journals.dart';
import '../application/link_update_plan.dart';
import '../application/link_updater.dart';
import '../application/relocated_links.dart';
import '../domain/link_update.dart';

/// A non-modal notice, shown when a vault opens, about link updates that
/// wait for the user: interrupted ones, ones that can still be undone,
/// and records that cannot be read (ADR-013, section 7). Shows nothing
/// otherwise.
class LinkUpdateNotice extends StatefulWidget {
  const LinkUpdateNotice({super.key, required this.updater});

  final LinkUpdater updater;

  @override
  State<LinkUpdateNotice> createState() => _LinkUpdateNoticeState();
}

class _LinkUpdateNoticeState extends State<LinkUpdateNotice> {
  List<PendingLinkUpdate> _pending = const <PendingLinkUpdate>[];
  StreamSubscription<void>? _changes;

  @override
  void initState() {
    super.initState();
    // An update applied, finished, undone, or dismissed anywhere in the
    // app changes what this offers.
    _changes = widget.updater.changes.listen((_) => unawaited(_refresh()));
    unawaited(_refresh());
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  Future<void> _refresh() async {
    final List<PendingLinkUpdate> pending;
    try {
      pending = await widget.updater.review();
    } on Exception {
      // The journals cannot be listed; the next open tries again. Nothing
      // is acted on without them.
      return;
    }
    if (mounted) {
      setState(() => _pending = pending);
    }
  }

  Future<void> _review() async {
    final PendingLinkUpdate first = _pending.firstWhere(
      (PendingLinkUpdate p) => p.awaitsDecision,
      orElse: () => _pending.first,
    );
    await showDialog<void>(
      context: context,
      builder: (BuildContext context) =>
          LinkUpdateReviewDialog(updater: widget.updater, pending: first),
    );
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    if (_pending.isEmpty) {
      return const SizedBox.shrink();
    }
    final bool unreadable = _pending.any(
      (PendingLinkUpdate p) => p.journal == null,
    );
    final bool interrupted = _pending.any(
      (PendingLinkUpdate p) => p.journal?.status.interrupted ?? false,
    );
    return NoticeBar(
      tone: interrupted || unreadable ? NoticeTone.warning : NoticeTone.info,
      message: interrupted
          ? 'A link update was interrupted. Some notes may have new links '
                'and others not yet.'
          : unreadable
          ? 'The record of a link update cannot be read. No note was '
                'changed because of it.'
          : 'A link update can still be undone.',
      actions: <Widget>[
        TextButton(onPressed: _review, child: const Text('Review')),
      ],
    );
  }
}

/// What one link update did or would do, with its choices: Finish, Undo,
/// Keep notes as they are, or Dismiss, depending on its state.
class LinkUpdateReviewDialog extends StatefulWidget {
  const LinkUpdateReviewDialog({
    super.key,
    required this.updater,
    required this.pending,
  });

  final LinkUpdater updater;
  final PendingLinkUpdate pending;

  @override
  State<LinkUpdateReviewDialog> createState() => _LinkUpdateReviewDialogState();
}

class _LinkUpdateReviewDialogState extends State<LinkUpdateReviewDialog> {
  bool _busy = false;
  String? _problem;
  LinkUpdateReport? _report;

  /// Where an unreadable record was moved aside, once it was.
  String? _keptAt;

  Future<void> _run(Future<LinkUpdateReport> Function() action) async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final LinkUpdateReport report = await action();
      if (mounted) {
        setState(() => _report = report);
      }
    } on LinkUpdateRefused catch (refused) {
      if (mounted) {
        setState(() => _problem = refused.message);
      }
    } on JournalWriteFailed catch (failure) {
      if (mounted) {
        setState(() => _problem = failure.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _dismiss({required bool keep}) async {
    final bool unreadable = widget.pending.journal == null;
    if (unreadable
        ? !await _confirmMoveAside(context)
        : widget.pending.dismissDiscardsOriginals &&
              !await _confirmDiscard(context, keep: keep)) {
      return;
    }
    setState(() => _busy = true);
    try {
      final String? keptAt = await widget.updater.dismiss(
        widget.pending.stored.id,
      );
      if (!mounted) {
        return;
      }
      if (keptAt == null) {
        Navigator.of(context).pop();
      } else {
        setState(() {
          _busy = false;
          _keptAt = keptAt;
        });
      }
    } on JournalWriteFailed catch (failure) {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = failure.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final String? keptAt = _keptAt;
    if (keptAt != null) {
      return AlertDialog(
        title: const Text('Record moved aside'),
        content: SizedBox(
          width: _dialogWidth,
          child: SelectableText(
            'It is kept unchanged at:\n$keptAt\n\nPlumo never deletes it '
            'and no longer uses it, so it does not block link updates or '
            'removing the vault.',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      );
    }
    final LinkUpdateReport? report = _report;
    if (report != null) {
      return AlertDialog(
        title: Text(_reportTitle(report)),
        content: SizedBox(
          width: _dialogWidth,
          child: LinkUpdateReportView(report: report),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      );
    }
    final String id = widget.pending.stored.id;
    final LinkUpdateJournal? journal = widget.pending.journal;
    final StoredJournal stored = widget.pending.stored;
    final List<Widget> actions = <Widget>[
      if (journal == null)
        TextButton(
          onPressed: _busy ? null : () => _dismiss(keep: false),
          child: const Text('Dismiss'),
        )
      else if (journal.status.interrupted) ...<Widget>[
        TextButton(
          onPressed: _busy ? null : () => _dismiss(keep: true),
          child: const Text('Keep notes as they are'),
        ),
        TextButton(
          onPressed: _busy ? null : () => _run(() => widget.updater.undo(id)),
          child: const Text('Undo'),
        ),
        TextButton(
          onPressed: _busy ? null : () => _run(() => widget.updater.finish(id)),
          child: const Text('Finish'),
        ),
      ] else ...<Widget>[
        TextButton(
          onPressed: _busy ? null : () => _dismiss(keep: false),
          child: const Text('Dismiss'),
        ),
        if (journal.status == JournalStatus.applied)
          TextButton(
            onPressed: _busy ? null : () => _run(() => widget.updater.undo(id)),
            child: const Text('Undo'),
          ),
      ],
    ];
    return AlertDialog(
      title: Text(journal?.description ?? 'Link update record'),
      content: SizedBox(
        width: _dialogWidth,
        child: switch (stored) {
          UnreadableJournal(:final String reason) => ListView(
            shrinkWrap: true,
            children: <Widget>[
              Text(
                'This record of a link update cannot be read, so it is not '
                'used and no note is changed because of it. $reason Until '
                'it is dismissed, it blocks new link updates and removing '
                'the vault. Dismissing moves it aside unchanged; it is never '
                'deleted.',
              ),
              if (_problem case final String problem) ...<Widget>[
                const SizedBox(height: Space.m),
                Text(
                  problem,
                  style: TextStyle(color: PlumoColors.of(context).danger),
                ),
              ],
            ],
          ),
          ReadableJournal() => _PendingView(
            pending: widget.pending,
            problem: _problem,
          ),
        },
      ),
      actions: actions,
    );
  }
}

const double _dialogWidth = 520;

String _reportTitle(LinkUpdateReport report) {
  final int failed = report.failed.length;
  final bool undo = report.journal.status == JournalStatus.undone;
  if (failed == 0) {
    return undo ? 'Link update undone' : 'Links updated';
  }
  return '$failed ${failed == 1 ? 'note was' : 'notes were'} not '
      '${undo ? 'restored' : 'updated'}';
}

class _PendingView extends StatelessWidget {
  const _PendingView({required this.pending, this.problem});

  final PendingLinkUpdate pending;
  final String? problem;

  @override
  Widget build(BuildContext context) {
    final LinkUpdateJournal journal = pending.journal!;
    final PlumoColors colors = PlumoColors.of(context);
    final String intro = switch (journal.status) {
      JournalStatus.applying =>
        'This link update stopped before it was done. Finish updates the '
            'notes that still have their old links; Undo puts back the old '
            'links. Notes changed since are left alone either way.',
      JournalStatus.undoing =>
        'Undoing this link update stopped before it was done. Undo puts '
            'back the remaining old links; Finish updates them all again.',
      JournalStatus.applied =>
        'Plumo keeps the old contents of these notes until you dismiss '
            'this update, so it can be undone.',
      JournalStatus.undone => 'This link update was undone.',
    };
    return ListView(
      shrinkWrap: true,
      children: <Widget>[
        Text(intro),
        const SizedBox(height: Space.m),
        for (final JournalEntry entry in journal.entries)
          _NoteRow(
            path: entry.path,
            status: _stateLabel(pending.states[entry.path]),
            ok:
                pending.states[entry.path] == NoteState.original ||
                pending.states[entry.path] == NoteState.updated,
          ),
        if (problem != null) ...<Widget>[
          const SizedBox(height: Space.m),
          Text(problem!, style: TextStyle(color: colors.danger)),
        ],
      ],
    );
  }
}

String _stateLabel(NoteState? state) => switch (state) {
  NoteState.original => 'Old links',
  NoteState.updated => 'New links',
  NoteState.missing => 'Missing; left alone',
  NoteState.changedElsewhere => 'Changed since; left alone',
  null => 'Unknown',
};

/// What happened to each note of an update, a finish, or an undo, and the
/// notes that were left out and why.
class LinkUpdateReportView extends StatelessWidget {
  const LinkUpdateReportView({super.key, required this.report});

  final LinkUpdateReport report;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    return ListView(
      shrinkWrap: true,
      children: <Widget>[
        for (final JournalEntry entry in report.journal.entries)
          _NoteRow(
            path: entry.path,
            status: _outcomeLabel(entry),
            ok: entry.outcome?.succeeded ?? false,
          ),
        for (final ExcludedNote note in report.journal.excluded)
          _NoteRow(
            path: note.path,
            status: 'Not updated: ${note.reason}',
            ok: false,
          ),
        if (report.problem case final String problem) ...<Widget>[
          const SizedBox(height: Space.m),
          Text(
            '$problem The notes are as listed; the next time the vault '
            'opens, this update is shown as interrupted.',
            style: TextStyle(color: colors.danger),
          ),
        ],
      ],
    );
  }
}

String _outcomeLabel(JournalEntry entry) => switch (entry.outcome) {
  NoteOutcome.updated => 'Updated',
  NoteOutcome.alreadyUpdated => 'Already updated',
  NoteOutcome.restored => 'Old links put back',
  NoteOutcome.alreadyOriginal => 'Already had the old links',
  NoteOutcome.changedElsewhere => 'Changed since; left alone',
  NoteOutcome.missing => 'Missing; left alone',
  NoteOutcome.writeFailed => 'Could not be written: ${entry.detail ?? ''}',
  NoteOutcome.damaged => 'Its record is damaged; left alone',
  null => 'Not done',
};

class _NoteRow extends StatelessWidget {
  const _NoteRow({required this.path, required this.status, required this.ok});

  final VaultPath path;
  final String status;
  final bool ok;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: Space.xxs, right: Space.s),
            child: Icon(
              ok ? PlumoIcons.check : PlumoIcons.warning,
              size: PlumoDensity.of(context).iconSize,
              color: ok ? colors.success : colors.warning,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('$path'),
                Text(
                  status,
                  style: type.small.copyWith(color: colors.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<bool> _confirmMoveAside(BuildContext context) async {
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: const Text('Move this record aside?'),
      content: const Text(
        'It is kept unchanged in Plumo\'s data folder and never deleted, but '
        'it is no longer used. No note is changed.',
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Move aside'),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

Future<bool> _confirmDiscard(BuildContext context, {required bool keep}) async {
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: Text(
        keep ? 'Keep the notes as they are?' : 'Dismiss this update?',
      ),
      content: const Text(
        'Plumo then forgets the old contents of these notes, and this update '
        'can no longer be finished or undone. The notes themselves are not '
        'changed.',
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(keep ? 'Keep as they are' : 'Dismiss'),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// Shows what [plan] would change and asks to confirm (ADR-013, section
/// 2). Completes with true when the user chose Update links.
Future<bool> confirmLinkUpdate(
  BuildContext context,
  LinkUpdatePlan plan,
) async {
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: Text(
        plan.isEmpty
            ? 'No links can be updated'
            : 'Update ${plan.linkCount} '
                  '${plan.linkCount == 1 ? 'link' : 'links'} in '
                  '${plan.notes.length} '
                  '${plan.notes.length == 1 ? 'note' : 'notes'}?',
      ),
      content: SizedBox(
        width: _dialogWidth,
        child: LinkUpdatePreview(plan: plan),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(plan.isEmpty ? 'Close' : 'Cancel'),
        ),
        if (!plan.isEmpty)
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Update links'),
          ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// Every note a plan would change, each link before and after, and the
/// notes it leaves out with the reason.
class LinkUpdatePreview extends StatelessWidget {
  const LinkUpdatePreview({super.key, required this.plan});

  final LinkUpdatePlan plan;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    final TextStyle code = type.small.copyWith(
      fontFamily: type.code.fontFamily,
      fontFamilyFallback: type.code.fontFamilyFallback,
    );
    return ListView(
      shrinkWrap: true,
      children: <Widget>[
        Text(
          'Only the link targets change; everything else in these notes '
          'stays as it is. The update can be undone afterwards.',
          style: type.small.copyWith(color: colors.textMuted),
        ),
        for (final PlannedNote note in plan.notes) ...<Widget>[
          const SizedBox(height: Space.m),
          Text(
            '${note.path}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          for (final LinkChange change in note.changes)
            Padding(
              padding: const EdgeInsets.only(top: Space.xs),
              child: Semantics(
                label:
                    'Line ${change.line}: ${change.before} becomes '
                    '${change.after}',
                excludeSemantics: true,
                child: Text.rich(
                  TextSpan(
                    children: <InlineSpan>[
                      TextSpan(
                        text: 'Line ${change.line}  ',
                        style: TextStyle(color: colors.textMuted),
                      ),
                      TextSpan(text: change.before, style: code),
                      const TextSpan(text: '  \u2192  '),
                      TextSpan(text: change.after, style: code),
                    ],
                  ),
                ),
              ),
            ),
        ],
        if (plan.excluded.isNotEmpty) ...<Widget>[
          const SizedBox(height: Space.m),
          Text(
            'Not updated',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          for (final ExcludedNote note in plan.excluded)
            _NoteRow(path: note.path, status: note.reason, ok: false),
        ],
      ],
    );
  }
}

/// A non-modal notice for the renames and moves whose links wait for the
/// user (ADR-011, section 8, step 2): Update links, which plans from the
/// current files, shows the preview, applies the update through its
/// journal, and reports per note; or Leave, which changes nothing.
class LinkUpdateOfferBar extends StatefulWidget {
  const LinkUpdateOfferBar({super.key, required this.notes});

  final NoteService notes;

  @override
  State<LinkUpdateOfferBar> createState() => _LinkUpdateOfferBarState();
}

class _LinkUpdateOfferBarState extends State<LinkUpdateOfferBar> {
  StreamSubscription<void>? _changes;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _changes = widget.notes.linkOffersChanged.listen((_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  Future<void> _tell(String title, String message) => showDialog<void>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  Future<void> _update(LinksToUpdate offer) async {
    final LinkUpdater? updater = widget.notes.linkUpdates;
    if (updater == null) {
      return;
    }
    setState(() => _busy = true);
    try {
      final LinkUpdatePlan plan;
      try {
        plan = await widget.notes.planLinkUpdate(offer.relocation);
      } on StorageFailure catch (failure) {
        await _tell('Links could not be checked', failure.message);
        return;
      }
      if (!mounted || !await confirmLinkUpdate(context, plan) || !mounted) {
        return;
      }
      final LinkUpdateReport report;
      try {
        report = await updater.apply(plan);
      } on LinkUpdateRefused catch (refused) {
        await _tell('Links were not updated', refused.message);
        return;
      }
      await widget.notes.dismissLinkOffer(offer);
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(_reportTitle(report)),
          content: SizedBox(
            width: _dialogWidth,
            child: LinkUpdateReportView(report: report),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<LinkUpdateOffer> offers = widget.notes.linkOffers;
    if (offers.isEmpty) {
      return const SizedBox.shrink();
    }
    final LinkUpdateOffer offer = offers.last;
    final Relocation moved = offer.relocation;
    final String change = moved.isRename
        ? 'Renamed "${moved.fromName}" to "${moved.toName}".'
        : 'Moved "${moved.fromName}" to '
              '${moved.to.parent.isRoot ? 'the vault' : moved.to.parent}.';
    final String more = <String>[
      if (offers.length > 1)
        ' ${offers.length - 1} earlier '
            '${offers.length == 2 ? 'change waits' : 'changes wait'} too.',
      if (offer.notSaved case final String notSaved) ' $notSaved',
    ].join();
    return switch (offer) {
      LinksToUpdate(:final int links, :final int notes, :final int leftOut) =>
        NoticeBar(
          tone: NoticeTone.info,
          message:
              <String>[
                change,
                if (notes > 0)
                  '$links ${links == 1 ? 'link' : 'links'} in $notes '
                      '${notes == 1 ? 'note' : 'notes'} no longer '
                      '${links == 1 ? 'leads' : 'lead'} to it.',
                if (leftOut > 0)
                  '$leftOut ${leftOut == 1 ? 'note' : 'notes'} with such links '
                      'cannot be updated.',
              ].join(' ') +
              more,
          actions: <Widget>[
            TextButton(
              onPressed: _busy
                  ? null
                  : () => widget.notes.dismissLinkOffer(offer),
              child: const Text('Leave'),
            ),
            TextButton(
              onPressed: _busy ? null : () => _update(offer),
              child: Text(notes > 0 ? 'Update links' : 'Review'),
            ),
          ],
        ),
      LinksNotChecked(:final String reason) => NoticeBar(
        tone: NoticeTone.warning,
        message: moved.from.isRoot
            // Saved offers that could not be read: the reason says it all.
            ? '$reason$more'
            : '$change Its links could not be checked: $reason Links that '
                  'no longer lead anywhere show so.$more',
        actions: <Widget>[
          TextButton(
            onPressed: () => widget.notes.dismissLinkOffer(offer),
            child: const Text('OK'),
          ),
        ],
      ),
    };
  }
}
