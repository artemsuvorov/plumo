import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/title_search.dart';

/// Search on a phone: a full screen with the field in the top bar and the
/// notes whose titles match below, from the whole vault. Choosing a note
/// opens it; back returns here with the query kept, and back again to the
/// folder. Titles only until M4 brings full-text search.
class TitleSearchPage extends StatefulWidget {
  const TitleSearchPage({
    super.key,
    required this.loadNotes,
    required this.onOpen,
  });

  final Future<List<VaultPath>> Function() loadNotes;

  /// Opens a note; the search screen waits until it is closed and then
  /// looks for notes again, as they may have been renamed.
  final Future<void> Function(VaultPath note) onOpen;

  @override
  State<TitleSearchPage> createState() => _TitleSearchPageState();
}

class _TitleSearchPageState extends State<TitleSearchPage> {
  final TextEditingController _query = TextEditingController();
  List<VaultPath> _notes = const <VaultPath>[];
  String? _failure;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final List<VaultPath> notes = await widget.loadNotes();
      if (mounted) {
        setState(() {
          _notes = notes;
          _failure = null;
        });
      }
    } on StorageFailure catch (error) {
      if (mounted) {
        setState(() => _failure = error.message);
      }
    }
  }

  Future<void> _open(VaultPath note) async {
    await widget.onOpen(note);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    final bool typed = _query.text.trim().isNotEmpty;
    final List<TitleMatch> matches = typed
        ? matchTitles(_notes, _query.text)
        : const <TitleMatch>[];
    final String? failure = _failure;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _query,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: 'Search note titles',
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
          ),
          onChanged: (_) => setState(() {}),
        ),
        actions: <Widget>[
          if (typed)
            IconButton(
              tooltip: 'Clear',
              onPressed: () => setState(_query.clear),
              icon: const Icon(PlumoIcons.close),
            ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (failure != null)
            NoticeBar(tone: NoticeTone.danger, message: failure),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.l,
              Space.s,
              Space.l,
              Space.xs,
            ),
            child: Semantics(
              liveRegion: true,
              child: Text(
                !typed
                    ? 'Type to search note titles'
                    : switch (matches.length) {
                        0 => 'No note title matches',
                        1 => '1 note',
                        final int n => '$n notes',
                      },
                style: type.small.copyWith(color: colors.textMuted),
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: matches.length,
              itemBuilder: (BuildContext context, int index) {
                final TitleMatch match = matches[index];
                final VaultPath folder = match.note.parent;
                return ListTile(
                  leading: const Icon(PlumoIcons.note),
                  title: MatchedText(
                    text: match.title,
                    matched: match.ranges,
                    style: type.body.copyWith(color: colors.text),
                  ),
                  subtitle: folder.isRoot ? null : Text(folder.toString()),
                  onTap: () => unawaited(_open(match.note)),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
