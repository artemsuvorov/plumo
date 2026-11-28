/// The conflicts list, the resolution view, and "Recently resolved
/// conflicts" (doc 16, "User-facing conflict handling"; ADR-018, sections
/// 2, 7, and 8). The views talk to a [ConflictsController]; they never read
/// files or run sync themselves.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/plumo_colors.dart';
import '../../../design/plumo_metrics.dart';
import '../../../design/plumo_typography.dart';
import '../application/conflict_state.dart';
import '../application/sync_step.dart';
import '../domain/conflict_data.dart';
import '../domain/conflict_resolution.dart';

/// One version of a conflict, as the resolution view shows it.
final class ConflictVersion {
  const ConflictVersion({
    required this.hash,
    required this.path,
    required this.bytes,
    required this.label,
  });

  final String hash;

  /// Where this version is, or would be kept.
  final String path;

  /// Null when its object is missing or damaged and the file is gone too.
  final Uint8List? bytes;
  final VersionLabel label;

  String get text =>
      bytes == null ? '' : utf8.decode(bytes!, allowMalformed: true);
}

/// The state and actions behind the conflict views.
final class ConflictsController extends ChangeNotifier {
  ConflictsController({
    required this.load,
    required this.localVersions,
    required this.readObject,
    required this.readFile,
    required this.resolve,
    required this.restore,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The vault's conflict data now.
  final Future<ConflictState> Function() load;

  /// The detecting device's own versions from its last sync report, by
  /// conflict ID: the only source of "this device's version" (owner,
  /// 2026-11-28). Empty when there is no such context.
  final Future<Map<String, String>> Function() localVersions;

  /// The bytes of a conflict object, checked against its hash, or null.
  final Future<Uint8List?> Function(String hash) readObject;

  /// The bytes of a vault file, or null.
  final Future<Uint8List?> Function(String path) readFile;

  /// Resolves under a sync record (SyncStep.resolve).
  final Future<SyncOutcome> Function(String conflictId, ResolutionPlan plan)
  resolve;

  /// Writes a recovered version: as a new note at a path, or over one.
  final Future<void> Function(String path, Uint8List bytes) restore;

  final DateTime Function() _now;

  ConflictState _state = ConflictState.none;
  Map<String, String> _local = const <String, String>{};
  bool _loading = true;
  String? _error;

  ConflictState get state => _state;
  bool get loading => _loading;

  /// Why the last action failed, for a message.
  String? get error => _error;

  List<ConflictRecord> get unresolved => _state.unresolved;

  List<({ResolutionEvent event, bool uncertainDate})> get recentlyResolved =>
      _state.recentlyResolvedAt(_now());

  Future<void> refresh() async {
    _loading = true;
    notifyListeners();
    _state = await load();
    _local = await localVersions();
    _loading = false;
    notifyListeners();
  }

  Map<String, VersionLabel> labelsOf(ConflictRecord r) =>
      versionLabelsOf(r, localVersion: _local[r.conflictId]);

  /// Both versions (one for delete vs. edit), ordered by label, never by
  /// which one sits at the note's path.
  Future<List<ConflictVersion>> versionsOf(ConflictRecord r) async {
    final Map<String, VersionLabel> labels = labelsOf(r);
    final List<ConflictVersion> out = <ConflictVersion>[];
    for (final ConflictSide s in r.sides) {
      if (s.hash == null) {
        continue;
      }
      Uint8List? bytes = await readObject(s.hash!);
      if (bytes == null) {
        final Uint8List? file = await readFile(s.path ?? r.placed.path!);
        if (file != null && contentHash(file) == s.hash) {
          bytes = file;
        }
      }
      out.add(
        ConflictVersion(
          hash: s.hash!,
          path: _keptPathOf(r, s),
          bytes: bytes,
          label: labels[s.hash!]!,
        ),
      );
    }
    out.sort(
      (ConflictVersion a, ConflictVersion b) => a.label.index - b.label.index,
    );
    return out;
  }

  /// Where keeping side [s] leaves its version: at its own name for a
  /// rename, at the note's path otherwise.
  static String _keptPathOf(ConflictRecord r, ConflictSide s) =>
      (r.kind == ConflictKind.renameVsEdit ||
              r.kind == ConflictKind.renameVsRename) &&
          s.path != null
      ? s.path!
      : r.placed.path!;

  Future<bool> apply(ConflictRecord r, ResolutionPlan plan) async {
    _error = null;
    final SyncOutcome outcome = await resolve(r.conflictId, plan);
    if (outcome is! SyncDone) {
      _error = 'The conflict was not resolved: $outcome';
      notifyListeners();
      return false;
    }
    await refresh();
    return true;
  }

  Future<void> restoreVersion(String path, Uint8List bytes) async {
    await restore(path, bytes);
    await refresh();
  }
}

/// Why a conflict needs the user, in plain words.
String reasonOf(ConflictRecord r) => switch (r.kind) {
  ConflictKind.bothModified => 'Changed on two devices',
  ConflictKind.addVsAdd => 'Created on two devices',
  ConflictKind.noBase => 'Differs, with no common version',
  ConflictKind.deleteVsEdit => 'Deleted on one device, changed on the other',
  ConflictKind.renameVsEdit => 'Renamed on one device, changed on the other',
  ConflictKind.renameVsRename => 'Renamed differently on two devices',
};

/// The conflicts list and the recently resolved ones.
class ConflictsPage extends StatefulWidget {
  const ConflictsPage({super.key, required this.controller});

  final ConflictsController controller;

  @override
  State<ConflictsPage> createState() => _ConflictsPageState();
}

class _ConflictsPageState extends State<ConflictsPage> {
  bool _showAll = false;

  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.refresh());
  }

  @override
  Widget build(BuildContext context) {
    final PlumoTypography type = PlumoTypography.of(context);
    final PlumoColors colors = PlumoColors.of(context);
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (BuildContext context, _) {
        final ConflictsController c = widget.controller;
        if (c.loading) {
          return const Center(child: CircularProgressIndicator());
        }
        final List<({ResolutionEvent event, bool uncertainDate})> resolved =
            _showAll
            ? <({ResolutionEvent event, bool uncertainDate})>[
                for (final ResolutionEvent e in c.state.events)
                  (
                    event: e,
                    uncertainDate: e.resolvedAt.isAfter(DateTime.now()),
                  ),
              ]
            : c.recentlyResolved;
        return ListView(
          padding: const EdgeInsets.all(Space.l),
          children: <Widget>[
            Text('Conflicts', style: type.title),
            const SizedBox(height: Space.s),
            if (c.unresolved.isEmpty)
              Text('No conflicts need your choice.', style: type.body)
            else
              for (final ConflictRecord r in c.unresolved)
                ListTile(
                  key: ValueKey<String>('conflict ${r.conflictId}'),
                  title: Text(r.placed.path ?? ''),
                  subtitle: Text(reasonOf(r)),
                  trailing: const Text('Resolve'),
                  onTap: () => unawaited(
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          appBar: AppBar(title: Text(r.placed.path ?? '')),
                          body: ConflictResolutionView(
                            controller: c,
                            record: r,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            const SizedBox(height: Space.xl),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _showAll
                        ? 'All resolved conflicts'
                        : 'Recently resolved conflicts',
                    style: type.label,
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _showAll = !_showAll),
                  child: Text(_showAll ? 'Show recent' : 'Show all'),
                ),
              ],
            ),
            if (resolved.isEmpty)
              Text('None.', style: type.body.copyWith(color: colors.textMuted))
            else
              for (final ({ResolutionEvent event, bool uncertainDate}) r
                  in resolved)
                _ResolvedTile(
                  controller: c,
                  event: r.event,
                  uncertainDate: r.uncertainDate,
                ),
            if (c.error != null)
              Padding(
                padding: const EdgeInsets.only(top: Space.m),
                child: Text(
                  c.error!,
                  style: type.body.copyWith(color: colors.danger),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _ResolvedTile extends StatelessWidget {
  const _ResolvedTile({
    required this.controller,
    required this.event,
    required this.uncertainDate,
  });

  final ConflictsController controller;
  final ResolutionEvent event;
  final bool uncertainDate;

  @override
  Widget build(BuildContext context) {
    final String when = event.resolvedAt.toLocal().toString().substring(0, 16);
    return ExpansionTile(
      title: Text(
        <String>{for (final FileRef f in event.kept) f.path}.join(', '),
      ),
      subtitle: Text('$when${uncertainDate ? ' (date uncertain)' : ''}'),
      children: <Widget>[
        for (final FileRef f in event.removed)
          ListTile(
            title: Text('Removed: ${f.path}'),
            trailing: Wrap(
              spacing: Space.s,
              children: <Widget>[
                TextButton(
                  onPressed: () =>
                      unawaited(_restore(context, f, overwrite: false)),
                  child: const Text('Restore as a new note'),
                ),
                TextButton(
                  onPressed: () =>
                      unawaited(_restore(context, f, overwrite: true)),
                  child: const Text('Restore over the note'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _restore(
    BuildContext context,
    FileRef f, {
    required bool overwrite,
  }) async {
    final Uint8List? bytes = await controller.readObject(f.hash);
    if (bytes == null || !context.mounted) {
      return;
    }
    if (overwrite) {
      final bool? sure = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: const Text('Restore over the note?'),
          content: Text(
            '${f.path} is replaced by the removed version. What it holds now '
            'stays recoverable in the next sync.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Restore'),
            ),
          ],
        ),
      );
      if (sure != true) {
        return;
      }
      await controller.restoreVersion(f.path, bytes);
      return;
    }
    await controller.restoreVersion(restoredPathOf(f.path), bytes);
  }
}

/// A new note's path for a restored version, beside the original.
String restoredPathOf(String path) {
  final int dot = path.lastIndexOf('.');
  final int slash = path.lastIndexOf('/');
  return dot > slash
      ? '${path.substring(0, dot)} (restored)${path.substring(dot)}'
      : '$path (restored)';
}

/// The two versions side by side, labelled by origin where this device
/// detected the conflict and neutrally otherwise, with every choice and no
/// version preselected.
class ConflictResolutionView extends StatefulWidget {
  const ConflictResolutionView({
    super.key,
    required this.controller,
    required this.record,
  });

  final ConflictsController controller;
  final ConflictRecord record;

  @override
  State<ConflictResolutionView> createState() => _ConflictResolutionViewState();
}

class _ConflictResolutionViewState extends State<ConflictResolutionView> {
  late final Future<List<ConflictVersion>> _versions = widget.controller
      .versionsOf(widget.record);
  bool _busy = false;

  ConflictRecord get _r => widget.record;

  Future<void> _apply(ResolutionPlan plan) async {
    setState(() => _busy = true);
    final bool done = await widget.controller.apply(_r, plan);
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    if (done) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final PlumoTypography type = PlumoTypography.of(context);
    return FutureBuilder<List<ConflictVersion>>(
      future: _versions,
      builder: (BuildContext context, AsyncSnapshot<List<ConflictVersion>> s) {
        final List<ConflictVersion>? versions = s.data;
        if (versions == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return ListView(
          padding: const EdgeInsets.all(Space.l),
          children: <Widget>[
            Text(reasonOf(_r), style: type.label),
            const SizedBox(height: Space.xs),
            Text(
              'The note stays readable and editable until you choose. Every '
              'version stays recoverable after you choose.',
              style: type.small,
            ),
            const SizedBox(height: Space.m),
            for (final ConflictVersion v in versions) _VersionCard(version: v),
            if (_r.kind == ConflictKind.deleteVsEdit)
              Text('The other change deleted this note.', style: type.body),
            const SizedBox(height: Space.m),
            Wrap(
              spacing: Space.s,
              runSpacing: Space.s,
              children: _choices(context, versions),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _choices(BuildContext context, List<ConflictVersion> versions) {
    final bool off = _busy;
    if (_r.kind == ConflictKind.deleteVsEdit) {
      return <Widget>[
        FilledButton(
          onPressed: off ? null : () => unawaited(_apply(keepEdit(_r))),
          child: const Text('Keep the edit'),
        ),
        OutlinedButton(
          onPressed: off ? null : () => unawaited(_confirmDelete(context)),
          child: const Text('Accept the deletion'),
        ),
      ];
    }
    return <Widget>[
      for (final ConflictVersion v in versions)
        OutlinedButton(
          key: ValueKey<String>('keep ${v.hash}'),
          onPressed: off || v.bytes == null
              ? null
              : () => unawaited(_apply(keepVersion(_r, v.path, v.bytes!))),
          child: Text('Keep ${labelText(v.label).toLowerCase()}'),
        ),
      OutlinedButton(
        onPressed: off ? null : () => unawaited(_merge(context, versions)),
        child: const Text('Edit a merged result'),
      ),
      if (_r.copy != null)
        OutlinedButton(
          onPressed: off ? null : () => unawaited(_keepBoth(context)),
          child: const Text('Keep both as separate notes'),
        ),
    ];
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final bool? sure = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Accept the deletion?'),
        content: const Text(
          'The note is deleted. Its edited version stays recoverable under '
          'resolved conflicts.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure == true) {
      await _apply(acceptDelete(_r));
    }
  }

  Future<void> _merge(
    BuildContext context,
    List<ConflictVersion> versions,
  ) async {
    final String? merged = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _TextDialog(
        title: 'Merged result',
        fieldKey: const ValueKey<String>('merged text'),
        confirm: 'Use this',
        multiline: true,
        starts: <String, String>{
          for (final ConflictVersion v in versions)
            'Start from ${labelText(v.label).toLowerCase()}': v.text,
        },
      ),
    );
    if (merged != null) {
      await _apply(mergedVersion(_r, Uint8List.fromList(utf8.encode(merged))));
    }
  }

  Future<void> _keepBoth(BuildContext context) async {
    final ConflictVersion copy = (await _versions).firstWhere(
      (ConflictVersion v) => v.hash == _r.copy!.hash,
    );
    if (!context.mounted || copy.bytes == null) {
      return;
    }
    final String? path = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _TextDialog(
        title: 'Keep both',
        fieldKey: const ValueKey<String>('copy name'),
        confirm: 'Keep both',
        label: 'Name of the other note',
        initial: restoredPathOf(_r.placed.path!)
            .replaceFirst('(restored)', '(other version)'),
      ),
    );
    if (path != null && path.trim().isNotEmpty) {
      await _apply(keepBoth(_r, copy.bytes!, path.trim()));
    }
  }
}

/// A dialog with one text field; it owns its controller, so the text
/// outlives the dialog's closing animation.
class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.fieldKey,
    required this.confirm,
    this.label,
    this.initial = '',
    this.multiline = false,
    this.starts = const <String, String>{},
  });

  final String title;
  final Key fieldKey;
  final String confirm;
  final String? label;
  final String initial;
  final bool multiline;

  /// Button text to the text it puts in the field.
  final Map<String, String> starts;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final TextEditingController _text = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 560,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (widget.starts.isNotEmpty)
            Wrap(
              spacing: Space.s,
              children: <Widget>[
                for (final MapEntry<String, String> s in widget.starts.entries)
                  TextButton(
                    onPressed: () => _text.text = s.value,
                    child: Text(s.key),
                  ),
              ],
            ),
          TextField(
            key: widget.fieldKey,
            controller: _text,
            maxLines: widget.multiline ? 12 : 1,
            minLines: widget.multiline ? 6 : 1,
            decoration: InputDecoration(labelText: widget.label),
          ),
        ],
      ),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () => Navigator.of(context).pop(_text.text),
        child: Text(widget.confirm),
      ),
    ],
  );
}

class _VersionCard extends StatelessWidget {
  const _VersionCard({required this.version});

  final ConflictVersion version;

  @override
  Widget build(BuildContext context) {
    final PlumoTypography type = PlumoTypography.of(context);
    final PlumoColors colors = PlumoColors.of(context);
    return Card(
      key: ValueKey<String>('version ${version.hash}'),
      child: Padding(
        padding: const EdgeInsets.all(Space.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(labelText(version.label), style: type.label),
            Text(
              version.path,
              style: type.small.copyWith(color: colors.textMuted),
            ),
            const SizedBox(height: Space.s),
            if (version.bytes == null)
              Text(
                'This version is not in the vault; it is in sync history.',
                style: type.body.copyWith(color: colors.warning),
              )
            else
              SelectableText(version.text, style: type.code),
          ],
        ),
      ),
    );
  }
}

/// How a file takes part in a conflict, for its badge (ADR-018, section 6).
enum ConflictMark { conflicted, copy }

/// The mark of [path] in [state]: a file of an unresolved conflict at its
/// note's path, or a copy (for as long as its record exists); null
/// otherwise. The placed version is never shown as chosen or preferred.
ConflictMark? conflictMarkOf(ConflictState state, String path) {
  for (final ConflictRecord r in state.records) {
    if (r.copy?.path == path) {
      return ConflictMark.copy;
    }
  }
  for (final ConflictRecord r in state.unresolved) {
    if (r.placed.path == path) {
      return ConflictMark.conflicted;
    }
  }
  return null;
}

/// The "in conflict" badge, the same on the note and on its copy.
class ConflictBadge extends StatelessWidget {
  const ConflictBadge({super.key, required this.mark});

  final ConflictMark mark;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    return Semantics(
      label: mark == ConflictMark.copy ? 'conflict copy' : 'in conflict',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Space.xs),
        decoration: BoxDecoration(
          border: Border.all(color: colors.warning),
          borderRadius: BorderRadius.circular(Space.xs),
        ),
        child: Text(
          mark == ConflictMark.copy ? 'other version' : 'in conflict',
          style: type.small.copyWith(color: colors.warning),
        ),
      ),
    );
  }
}

/// The banner above a conflicted note or its copy: what happened, that the
/// note stays editable, and the way to resolve.
class ConflictBanner extends StatelessWidget {
  const ConflictBanner({
    super.key,
    required this.record,
    required this.mark,
    required this.onResolve,
  });

  final ConflictRecord record;
  final ConflictMark mark;
  final VoidCallback onResolve;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    return Material(
      color: colors.warning.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.all(Space.s),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                mark == ConflictMark.copy
                    ? 'Another version of ${record.placed.path}. '
                          '${reasonOf(record)}.'
                    : '${reasonOf(record)}. You can keep editing; the other '
                          'version is kept until you choose.',
                style: type.body,
              ),
            ),
            TextButton(onPressed: onResolve, child: const Text('Resolve')),
          ],
        ),
      ),
    );
  }
}
