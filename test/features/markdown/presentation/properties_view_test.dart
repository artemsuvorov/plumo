import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/tag_name.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';
import 'package:plumo/features/markdown/presentation/properties_view.dart';

import '../../../support/plumo_test_theme.dart';

void main() {
  late List<String> opened;

  Future<void> show(WidgetTester tester, String source) async {
    opened = <String>[];
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Scaffold(
          body: MarkdownView(
            document: parseMarkdown(source),
            onOpenTag: (Tag tag) => opened.add(tag.name),
          ),
        ),
      ),
    );
  }

  List<String> shownText(WidgetTester tester) => tester
      .widgetList<RichText>(find.byType(RichText))
      .map((RichText r) => r.text.toPlainText(includeSemanticsLabels: false))
      .toList();

  testWidgets('front matter shows as properties, not a rule and a heading', (
    WidgetTester tester,
  ) async {
    await show(
      tester,
      '---\ntags: [Work, plumo/m1]\nstatus: draft\n---\n# H\n',
    );
    expect(find.byType(PropertiesView), findsOneWidget);
    expect(find.text('#Work'), findsOneWidget);
    expect(find.text('#plumo/m1'), findsOneWidget);
    // The content as written, keys Plumo does not read included.
    expect(find.text('tags: [Work, plumo/m1]\nstatus: draft'), findsOneWidget);
    expect(shownText(tester), isNot(contains('status: draft\n---')));
    expect(find.text('H'), findsOneWidget);
  });

  testWidgets('a tag chip opens its tag', (WidgetTester tester) async {
    await show(tester, '---\ntags: [Work]\n---\nBody\n');
    await tester.tap(find.text('#Work'));
    expect(opened, <String>['Work']);
  });

  testWidgets('malformed front matter is shown raw with a note', (
    WidgetTester tester,
  ) async {
    await show(tester, '---\ntags: [a\n---\nBody\n');
    expect(find.text('tags: [a'), findsOneWidget);
    expect(
      find.textContaining('These properties could not be read'),
      findsOneWidget,
    );
    expect(find.text('Body'), findsOneWidget);
  });

  testWidgets('unsupported tag values are named, as written', (
    WidgetTester tester,
  ) async {
    await show(tester, '---\ntags: [ok, "#x", 2024]\n---\n');
    expect(find.text('#ok'), findsOneWidget);
    expect(find.text('Not a tag: "#x"'), findsOneWidget);
    expect(find.text('Not a tag: 2024'), findsOneWidget);
  });

  testWidgets('a note that is only front matter is not empty', (
    WidgetTester tester,
  ) async {
    await show(tester, '---\nstatus: draft\n---\n');
    expect(find.text('This note is empty.'), findsNothing);
    expect(find.text('status: draft'), findsOneWidget);
  });

  testWidgets('an empty block shows nothing', (WidgetTester tester) async {
    await show(tester, '---\n---\nBody\n');
    expect(find.byType(PropertiesView), findsNothing);
    expect(find.text('Body'), findsOneWidget);
  });

  testWidgets('inline tags are drawn and open their tag', (
    WidgetTester tester,
  ) async {
    await show(tester, 'Plan #todo and [see #x](https://a.b)\n');
    expect(shownText(tester), <String>['Plan #todo and see #x']);
    final RichText text = tester.widget<RichText>(find.byType(RichText));
    TextSpan? tagSpan;
    text.text.visitChildren((InlineSpan span) {
      if (span is TextSpan && span.text == '#todo') {
        tagSpan = span;
      }
      return true;
    });
    expect(tagSpan, isNotNull);
    (tagSpan!.recognizer! as TapGestureRecognizer).onTap!();
    expect(opened, <String>['todo']);
  });
}
