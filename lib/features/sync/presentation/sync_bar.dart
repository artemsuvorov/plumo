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
  });

  final SyncStatusController status;

  /// How many conflicts need a choice.
  final int conflicts;
  final VoidCallback? onOpenConflicts;

  /// How many files of the vault stay on this device only.
  final int localOnly;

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
