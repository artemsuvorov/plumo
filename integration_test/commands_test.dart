import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/workspace/presentation/note_tab_strip.dart';

import 'support/app_driver.dart';

/// M3.5 slice 6 on Windows: the command palette runs commands, and Copy
/// path puts the real location on the clipboard. The clipboard is the
/// test's own, so running the suite leaves the user's clipboard alone.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('commands');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('the palette runs a command; Copy path copies the location', (
    tester,
  ) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    final List<String> clipboard = isolateClipboard(tester);
    await app.start();
    await app.createVault('Desk');

    // New note from the palette, typed and chosen with Enter.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    final Finder field = find.widgetWithText(TextField, 'Type a command');
    await app.pumpUntilFound(field);
    await tester.enterText(field, 'new note');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await app.pumpUntilFound(app.editorField());
    expect(app.noteFile('Desk/Untitled.md').existsSync(), isTrue);

    // Copy path from the tab's menu.
    final TestGesture right = await tester.startGesture(
      tester.getCenter(
        find.descendant(
          of: find.byType(NoteTabStrip),
          matching: find.text('Untitled'),
        ),
      ),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await right.up();
    await right.removePointer();
    await app.tapWhenShown(find.text('Copy path'));

    expect(clipboard, <String>[
      p.join(documents.path, 'Plumo', 'Desk', 'Untitled.md'),
    ]);
  }, skip: !Platform.isWindows);
}

/// Keeps clipboard calls inside the test: what the app copies is recorded
/// in the returned list and read back from it, never from the system
/// clipboard. Every other platform call still reaches the real engine.
List<String> isolateClipboard(WidgetTester tester) {
  final TestDefaultBinaryMessenger messenger =
      tester.binding.defaultBinaryMessenger;
  const MethodCodec codec = JSONMethodCodec();
  final String channel = SystemChannels.platform.name;
  final List<String> copied = <String>[];
  messenger.setMockMessageHandler(channel, (ByteData? message) async {
    final MethodCall call = codec.decodeMethodCall(message);
    switch (call.method) {
      case 'Clipboard.setData':
        copied.add(
          (call.arguments as Map<Object?, Object?>)['text']! as String,
        );
        return codec.encodeSuccessEnvelope(null);
      case 'Clipboard.getData':
        return codec.encodeSuccessEnvelope(
          copied.isEmpty ? null : <String, Object>{'text': copied.last},
        );
      case 'Clipboard.hasStrings':
        return codec.encodeSuccessEnvelope(<String, Object>{
          'value': copied.isNotEmpty,
        });
    }
    return messenger.delegate.send(channel, message);
  });
  addTearDown(() => messenger.setMockMessageHandler(channel, null));
  return copied;
}
