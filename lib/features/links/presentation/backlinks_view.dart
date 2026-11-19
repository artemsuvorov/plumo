import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../index/application/vault_index.dart';
import '../../index/domain/backlink.dart';
import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/vault_path.dart';

/// The notes that link to [note], with the words around each link
/// (ADR-011, section 7). Shown in the side panel on Windows and in a sheet
/// on Android.
///
/// Backlinks come from the vault's [index], never from scanning files.
/// While the index cannot answer (opening, rebuilding, or dirty) the view
/// says so and asks again when the index is idle; it also asks again
/// whenever the index has caught up with a change, so it stays current
/// as notes are edited, created, renamed, moved, and deleted.
class BacklinksView extends StatefulWidget {
  const BacklinksView({
    super.key,
    required this.index,
    required this.note,
    required this.onOpen,
  });

  final VaultIndex? index;
  final VaultPath note;

  /// Opens the note that holds [link].
  final ValueChanged<Backlink> onOpen;

  @override
  State<BacklinksView> createState() => _BacklinksViewState();
}

class _BacklinksViewState extends State<BacklinksView> {
  List<Backlink>? _links;
  bool _waiting = false;
  StreamSubscription<bool>? _busy;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _listen();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(BacklinksView old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) {
      unawaited(_busy?.cancel());
      _listen();
    }
    if (old.note != widget.note || old.index != widget.index) {
      unawaited(_load());
    }
  }

  void _listen() {
    // Every time the index has caught up, its answer may have changed.
    _busy = widget.index?.busyChanges.listen((bool busy) {
      if (!busy) {
        unawaited(_load());
      }
    });
  }

  @override
  void dispose() {
    unawaited(_busy?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    final VaultIndex? index = widget.index;
    if (index == null) {
      return;
    }
    final int asked = ++_asked;
    final List<Backlink>? links = await index.backlinks(widget.note);
    if (!mounted || asked != _asked) {
      return; // A newer question is on its way.
    }
    setState(() {
      _waiting = links == null;
      _links = links ?? _links;
    });
  }

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final List<Backlink>? links = _links;
    final Widget? notice = switch ((widget.index, links, _waiting)) {
      (null, _, _) => const Text(
        'Backlinks need the search index, which could not be started.',
      ),
      (_, null, true) => const Text(
        'The search index is updating. Backlinks appear when it is ready.',
      ),
      (_, null, false) => const Center(child: CircularProgressIndicator()),
      (_, final List<Backlink> l, _) when l.isEmpty => const Text(
        'No other notes link here.',
      ),
      _ => null,
    };
    if (notice != null) {
      return Padding(
        padding: const EdgeInsets.all(Space.l),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: colors.textMuted),
          child: notice,
        ),
      );
    }
    final List<(VaultPath, List<Backlink>)> groups = _bySource(links!);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: Space.s),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.l,
            vertical: Space.xs,
          ),
          child: Text(
            _summary(links.length, groups.length),
            style: TextStyle(color: colors.textMuted),
          ),
        ),
        for (final (VaultPath source, List<Backlink> from) in groups) ...[
          _SourceHeader(source: source),
          for (final Backlink link in from)
            _BacklinkRow(link: link, onOpen: () => widget.onOpen(link)),
        ],
      ],
    );
  }

  static String _summary(int links, int notes) {
    final String l = links == 1 ? '1 link' : '$links links';
    final String n = notes == 1 ? '1 note' : '$notes notes';
    return '$l from $n';
  }

  static List<(VaultPath, List<Backlink>)> _bySource(List<Backlink> links) {
    final List<(VaultPath, List<Backlink>)> out =
        <(VaultPath, List<Backlink>)>[];
    for (final Backlink link in links) {
      if (out.isEmpty || out.last.$1 != link.source) {
        out.add((link.source, <Backlink>[]));
      }
      out.last.$2.add(link);
    }
    return out;
  }
}

/// The source note's title, with its folder beside it.
class _SourceHeader extends StatelessWidget {
  const _SourceHeader({required this.source});

  final VaultPath source;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.l, Space.m, Space.l, Space.xs),
      child: Row(
        children: <Widget>[
          Icon(
            PlumoIcons.note,
            size: PlumoDensity.of(context).iconSize,
            color: colors.textMuted,
          ),
          const SizedBox(width: Space.s),
          Flexible(
            child: Text(
              noteTitleOf(source),
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (!source.parent.isRoot) ...<Widget>[
            const SizedBox(width: Space.s),
            Flexible(
              child: Text(
                '${source.parent}',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.textMuted),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// One link: the words around it with the link's text in bold, and for a
/// link that may mean several notes, a mark naming the others.
class _BacklinkRow extends StatelessWidget {
  const _BacklinkRow({required this.link, required this.onOpen});

  final Backlink link;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final String text = link.context;
    return InkWell(
      onTap: onOpen,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Space.l + Space.l,
          Space.xs,
          Space.l,
          Space.s,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  TextSpan(text: text.substring(0, link.contextStart)),
                  TextSpan(
                    text: text.substring(link.contextStart, link.contextEnd),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  TextSpan(text: text.substring(link.contextEnd)),
                ],
              ),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
            if (link.ambiguous)
              Padding(
                padding: const EdgeInsets.only(top: Space.xs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      PlumoIcons.warning,
                      size: PlumoDensity.of(context).iconSize,
                      color: colors.warning,
                    ),
                    const SizedBox(width: Space.xs),
                    Expanded(
                      child: Text(
                        'Ambiguous: may also mean '
                        '${link.alsoMeans.map(_place).join(', ')}',
                        style: TextStyle(color: colors.textMuted),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _place(VaultPath note) => note.parent.isRoot
      ? noteTitleOf(note)
      : '${note.parent}/${noteTitleOf(note)}';
}
