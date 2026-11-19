import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/inline_name_field.dart';

import '../support/plumo_test_theme.dart';

/// Regression tests for an intermittent failure of the Windows integration
/// suite (2026-11-19): when the app window lost focus at the OS level
/// while a name was being edited, Flutter parked focus on the root scope,
/// the field took that for the user leaving it, and ended the edit (or
/// applied a half-typed name). Switching windows must not end editing.
void main() {
  late List<String> submitted;
  late int done;

  Future<void> show(WidgetTester tester) async {
    submitted = <String>[];
    done = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Scaffold(
          body: Column(
            children: <Widget>[
              InlineNameField(
                initialValue: 'Draft',
                onSubmit: (String name) async {
                  submitted.add(name);
                  return null;
                },
                onDone: () => done++,
              ),
              const TextField(key: Key('elsewhere')),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder field() => find.descendant(
    of: find.byType(InlineNameField),
    matching: find.byType(EditableText),
  );

  bool fieldHasFocus(WidgetTester tester) =>
      tester.state<EditableTextState>(field()).widget.focusNode.hasFocus;

  /// What the platform reports when the app window loses or regains focus.
  void windowFocus(WidgetTester tester, {required bool focused}) {
    tester.binding.handleViewFocusChanged(
      ViewFocusEvent(
        viewId: tester.view.viewId,
        state: focused ? ViewFocusState.focused : ViewFocusState.unfocused,
        direction: ViewFocusDirection.undefined,
      ),
    );
  }

  testWidgets('the window losing focus does not end editing', (tester) async {
    await show(tester);
    expect(fieldHasFocus(tester), isTrue);

    windowFocus(tester, focused: false);
    await tester.pump();

    expect(
      FocusManager.instance.primaryFocus,
      FocusManager.instance.rootScope,
      reason: 'Flutter parks focus while the window is away',
    );
    expect(done, 0);
    expect(submitted, isEmpty);
    expect(field(), findsOne);

    windowFocus(tester, focused: true);
    await tester.pump();
    expect(fieldHasFocus(tester), isTrue);
    expect(done, 0);
  });

  testWidgets('a name typed before switching windows is applied only when '
      'the user commits it', (tester) async {
    await show(tester);
    await tester.enterText(field(), 'Plan');

    windowFocus(tester, focused: false);
    await tester.pump();
    expect(submitted, isEmpty, reason: 'not applied by switching windows');

    windowFocus(tester, focused: true);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    expect(submitted, <String>['Plan']);
    expect(done, 1);
  });

  testWidgets('leaving the field for another one in the app still applies '
      'the name, also after the window was away', (tester) async {
    await show(tester);
    await tester.enterText(field(), 'Plan');
    windowFocus(tester, focused: false);
    await tester.pump();
    windowFocus(tester, focused: true);
    await tester.pump();

    await tester.tap(find.byKey(const Key('elsewhere')));
    await tester.pump();

    expect(submitted, <String>['Plan']);
    expect(done, 1);
  });

  testWidgets('focus coming back somewhere else ends editing', (tester) async {
    await show(tester);
    windowFocus(tester, focused: false);
    await tester.pump();

    // The window comes back with focus on another control.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.tap(find.byKey(const Key('elsewhere')));
    await tester.pump();

    expect(done, 1, reason: 'unchanged name: editing simply ends');
    expect(submitted, isEmpty);
  });

  testWidgets('Escape still gives up', (tester) async {
    await show(tester);
    await tester.enterText(field(), 'Plan');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(submitted, isEmpty);
    expect(done, 1);
  });
}
