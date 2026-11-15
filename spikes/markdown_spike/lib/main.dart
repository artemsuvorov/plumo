/// M3.0 spike harness. Four tabs over the same source text, for manual checks
/// on Windows and Android. Not application code.
library;

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart' as fmp;
import 'package:live_markdown_editor/live_markdown_editor.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures.dart';
import 'model.dart';
import 'reading_view.dart';
import 'styled_controller.dart';

void main() => runApp(const SpikeApp());

class SpikeApp extends StatelessWidget {
  const SpikeApp({this.dark = true, this.initialText = fixture, super.key});

  final bool dark;
  final String initialText;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Markdown spike',
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        colorSchemeSeed: const Color(0xFF6A4BC4),
      ),
      home: SpikeHome(initialText: initialText),
    );
  }
}

class SpikeHome extends StatefulWidget {
  const SpikeHome({required this.initialText, super.key});

  final String initialText;

  @override
  State<SpikeHome> createState() => SpikeHomeState();
}

class SpikeHomeState extends State<SpikeHome> {
  late final StyledMarkdownController styled = StyledMarkdownController(
    text: widget.initialText,
  );
  late final MarkdownEditorController live = MarkdownEditorController(
    text: widget.initialText,
  );
  String lastLink = '';

  @override
  void dispose() {
    styled.dispose();
    live.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(lastLink.isEmpty ? 'Markdown spike' : 'Link: $lastLink'),
          bottom: const TabBar(
            isScrollable: true,
            tabs: <Widget>[
              Tab(text: 'Own widgets'),
              Tab(text: 'flutter_markdown_plus'),
              Tab(text: 'Styled source'),
              Tab(text: 'live_markdown_editor'),
            ],
          ),
        ),
        body: TabBarView(
          physics: const NeverScrollableScrollPhysics(),
          children: <Widget>[
            ListenableBuilder(
              listenable: styled,
              builder: (BuildContext context, _) => ReadingView(
                key: const Key('own'),
                document: parseMarkdown(styled.text),
                onLink: (String d, {required bool wiki}) =>
                    setState(() => lastLink = wiki ? '[[$d]]' : d),
              ),
            ),
            ListenableBuilder(
              listenable: styled,
              builder: (BuildContext context, _) => fmp.Markdown(
                key: const Key('fmp'),
                data: styled.text,
                selectable: true,
                onTapLink: (String text, String? href, String title) =>
                    setState(() => lastLink = href ?? ''),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                key: const Key('styled'),
                controller: styled,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                decoration: const InputDecoration(border: InputBorder.none),
              ),
            ),
            Column(
              children: <Widget>[
                ListenableBuilder(
                  listenable: live,
                  builder: (BuildContext context, _) => Row(
                    children: <Widget>[
                      for (final MarkdownEditorMode m
                          in MarkdownEditorMode.values)
                        TextButton(
                          key: Key('mode-${m.name}'),
                          onPressed: () => live.mode = m,
                          child: Text(
                            m.name,
                            style: TextStyle(
                              fontWeight: live.mode == m
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                      TextButton(
                        key: const Key('undo'),
                        onPressed: live.canUndo ? live.undo : null,
                        child: const Text('undo'),
                      ),
                      TextButton(
                        key: const Key('redo'),
                        onPressed: live.canRedo ? live.redo : null,
                        child: const Text('redo'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: LiveMarkdownEditor(
                    key: const Key('live'),
                    controller: live,
                    theme: dark
                        ? MarkdownEditorThemeData.dark()
                        : MarkdownEditorThemeData.light(),
                    onLinkTap: (String d) => setState(() => lastLink = d),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
