import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../application/sync_step.dart';
import 'sync_status.dart';

/// The sync status of a bound vault and its actions: Sync; Cancel, shown
/// as unavailable once sending has started; Retry for a blocked step; the
/// conflicts that need a choice (doc 18; M6, slice 11).
class SyncBar extends StatelessWidget {
  const SyncBar({
    super.key,
    required this.status,
    this.conflicts = 0,
    this.onOpenConflicts,
    this.localOnly = 0,
    this.extraActions = const <({String label, VoidCallback run})>[],
  });

  final SyncStatusController status;

  /// How many conflicts need a choice.
  final int conflicts;
  final VoidCallback? onOpenConflicts;

  /// How many files of the vault stay on this device only.
  final int localOnly;

  /// Actions the panel adds for the current state.
  final List<({String label, VoidCallback run})> extraActions;

  Future<void> _sync(BuildContext context) async {
    final SyncOutcome outcome = await status.syncNow();
    if (outcome is SyncNeedsConfirmation && context.mounted) {
      final bool? yes = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) =>
            MassDeletionDialog(confirmation: outcome),
      );
      if (yes ?? false) {
        await status.syncNow(massDeletionConfirmed: true);
      }
    }
  }

  Future<void> _review(BuildContext context, List<String> review) async {
    final Set<String>? remove = await showDialog<Set<String>>(
      context: context,
      builder: (BuildContext context) => ReconnectReviewDialog(files: review),
    );
    if (remove != null) {
      await status.finishReview(remove);
    }
  }

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    return ListenableBuilder(
      listenable: status,
      builder: (BuildContext context, Widget? _) {
        final SyncStatusText text = status.text;
        final Widget line = Row(
          children: <Widget>[
            if (status.running)
              SizedBox.square(
                dimension: PlumoDensity.of(context).iconSize,
                child: const CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(
                text.problem ? PlumoIcons.warning : PlumoIcons.sync,
                size: PlumoDensity.of(context).iconSize,
                color: text.problem ? colors.warning : colors.textMuted,
              ),
            const SizedBox(width: Space.xs),
            Expanded(
              child: Text(
                text.headline,
                key: const ValueKey<String>('sync headline'),
                overflow: TextOverflow.ellipsis,
                style: type.small,
              ),
            ),
          ],
        );
        return Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.s,
            vertical: Space.xs,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (text.detail case final String detail)
                Tooltip(message: detail, child: line)
              else
                line,
              if (text.detail case final String detail when text.problem)
                Padding(
                  padding: const EdgeInsets.only(top: Space.xs),
                  child: Text(
                    detail,
                    key: const ValueKey<String>('sync detail'),
                    style: type.small.copyWith(color: colors.textMuted),
                  ),
                ),
              if (localOnly > 0)
                Tooltip(
                  message: localOnlyExplanation,
                  child: Row(
                    children: <Widget>[
                      Icon(
                        PlumoIcons.notSynced,
                        size: PlumoDensity.of(context).iconSize,
                        color: colors.textMuted,
                      ),
                      const SizedBox(width: Space.xs),
                      Expanded(
                        child: Text(
                          localOnly == 1
                              ? '1 file stays on this device only'
                              : '$localOnly files stay on this device only',
                          style: type.small.copyWith(color: colors.textMuted),
                        ),
                      ),
                    ],
                  ),
                ),
              Wrap(
                spacing: Space.xs,
                children: <Widget>[
                  if (!status.running)
                    TextButton(
                      onPressed: () => unawaited(_sync(context)),
                      child: const Text('Sync'),
                    ),
                  if (!status.running)
                    Tooltip(
                      message:
                          'Compares this device with the synced copy. '
                          'Nothing is sent or changed.',
                      child: TextButton(
                        onPressed: () => unawaited(status.checkNow()),
                        child: const Text('Check now'),
                      ),
                    ),
                  if (status.running && status.canCancel)
                    TextButton(
                      onPressed: status.cancel,
                      child: const Text('Cancel'),
                    ),
                  // Shown, unavailable, with the reason (owner, 2026-11-25).
                  if (status.running && !status.canCancel)
                    const Tooltip(
                      message: pushNotCancellable,
                      child: TextButton(onPressed: null, child: Text('Cancel')),
                    ),
                  if (status.canReconnect)
                    TextButton(
                      onPressed: () => unawaited(status.reconnect()),
                      child: const Text('Reconnect sync'),
                    ),
                  if (status.review case final List<String> review)
                    TextButton(
                      onPressed: () => unawaited(_review(context, review)),
                      child: const Text('Review files'),
                    ),
                  for (final (:String label, :VoidCallback run) in extraActions)
                    TextButton(onPressed: run, child: Text(label)),
                  if (status.canRetry)
                    TextButton(
                      onPressed: () => unawaited(status.retry()),
                      child: const Text('Retry'),
                    ),
                  if (conflicts > 0 && onOpenConflicts != null)
                    TextButton(
                      onPressed: onOpenConflicts,
                      child: Text(
                        conflicts == 1 ? '1 conflict' : '$conflicts conflicts',
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// After Reconnect sync: each file found on one side only, kept unless the
/// user removes it (ADR-015, section 4). Removing asks once more. Pops the
/// set to remove, or null to decide later.
class ReconnectReviewDialog extends StatefulWidget {
  const ReconnectReviewDialog({super.key, required this.files});

  final List<String> files;

  @override
  State<ReconnectReviewDialog> createState() => _ReconnectReviewDialogState();
}

class _ReconnectReviewDialogState extends State<ReconnectReviewDialog> {
  final Set<String> _remove = <String>{};

  Future<void> _done() async {
    if (_remove.isNotEmpty) {
      final bool? yes = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(
            _remove.length == 1
                ? 'Remove 1 file?'
                : 'Remove ${_remove.length} files?',
          ),
          content: const Text(
            'They are deleted from this vault, and the next sync deletes '
            'them on other devices too.',
          ),
          actions: <Widget>[
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Remove'),
            ),
          ],
        ),
      );
      if (!(yes ?? false)) {
        return;
      }
    }
    if (mounted) {
      Navigator.of(context).pop(Set<String>.of(_remove));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Keep or remove'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'These files are on only one side. Without the lost history, '
              'a file deleted on one side looks the same as a file added on '
              'the other. Every file is kept unless you remove it.',
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: <Widget>[
                  for (final String f in widget.files)
                    CheckboxListTile(
                      key: ValueKey<String>('keep $f'),
                      title: Text(f),
                      subtitle: Text(_remove.contains(f) ? 'Remove' : 'Keep'),
                      value: !_remove.contains(f),
                      onChanged: (bool? keep) => setState(
                        () =>
                            (keep ?? true) ? _remove.remove(f) : _remove.add(f),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Later'),
        ),
        TextButton(onPressed: _done, child: const Text('Done')),
      ],
    );
  }
}

/// "Sync would delete most of this vault's notes": asks before anything
/// changes (ADR-015, section 3). Keep is the default.
class MassDeletionDialog extends StatelessWidget {
  const MassDeletionDialog({super.key, required this.confirmation});

  final SyncNeedsConfirmation confirmation;

  @override
  Widget build(BuildContext context) {
    final List<String> deleted = confirmation.deletion.deleted;
    return AlertDialog(
      title: const Text('Delete most of the notes?'),
      content: SingleChildScrollView(
        child: Text(
          'This sync would delete ${deleted.length} of '
          '${confirmation.deletion.tracked} notes:\n'
          '${deleted.take(20).join('\n')}'
          '${deleted.length > 20 ? '\n...' : ''}\n\n'
          'Nothing changes unless you confirm.',
        ),
      ),
      actions: <Widget>[
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Keep the notes'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete them'),
        ),
      ],
    );
  }
}
