import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/markdown/domain/link_target.dart';
import 'package:plumo/features/markdown/presentation/external_links.dart';

import '../../../support/plumo_test_theme.dart';

void main() {
  late List<Uri> opened;

  Future<void> pumpLink(
    WidgetTester tester,
    String destination, {
    ExternalLinkOpener? open,
    bool provide = true,
  }) async {
    opened = <Uri>[];
    final Widget page = Scaffold(
      body: Builder(
        builder: (BuildContext context) => TextButton(
          onPressed: () => followLink(context, destination),
          child: const Text('follow'),
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: provide
            ? ExternalLinks(
                open:
                    open ??
                    (Uri uri) async {
                      opened.add(uri);
                      return true;
                    },
                child: page,
              )
            : page,
      ),
    );
    await tester.tap(find.text('follow'));
    await tester.pump();
  }

  testWidgets('an allowed link goes to the opener', (tester) async {
    await pumpLink(tester, 'https://example.com/a');

    expect(opened, <Uri>[Uri.parse('https://example.com/a')]);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a refused link is explained and never reaches the opener', (
    tester,
  ) async {
    await pumpLink(tester, 'javascript:alert(1)');

    expect(opened, isEmpty);
    expect(find.textContaining('"javascript:" links are not opened'), findsOne);
  });

  testWidgets('a note link says it is not supported yet', (tester) async {
    await pumpLink(tester, 'Other note.md');

    expect(opened, isEmpty);
    expect(find.textContaining('not supported yet'), findsOne);
  });

  testWidgets('a link nothing can open is reported', (tester) async {
    await pumpLink(
      tester,
      'https://example.com',
      open: (Uri uri) async => false,
    );

    expect(find.textContaining('could not be opened'), findsOne);
  });

  testWidgets('without an opener the link is reported, not dropped', (
    tester,
  ) async {
    await pumpLink(tester, 'https://example.com', provide: false);

    expect(find.textContaining('could not be opened'), findsOne);
  });
}
