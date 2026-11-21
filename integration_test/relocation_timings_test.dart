import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/design/design.dart';

import 'support/app_driver.dart';

/// M4 slice 8 on the real platform: renaming a note in a vault of 5,000
/// notes, which reads the whole vault on a background isolate, with the
/// UI isolate's longest pause measured while it does. Reported as
/// RELOCATION_TIMINGS; the bounds are loose, to catch a regression such
/// as the reading coming back to the UI isolate, not to benchmark.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('relocation_5k');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('renaming in a 5,000-note vault', (tester) async {
    const int count = 5000;
    const int linking = 250;
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Big');
    final String root = p.join(documents.path, 'Plumo', 'Big');
    File(p.join(root, 'Plan.md')).writeAsStringSync('# Plan\n');
    for (int i = 0; i < count; i++) {
      final File note = File(
        p.join(root, 'Notes', 'Folder ${i % 50}', 'Note $i.md'),
      )..parent.createSync(recursive: true);
      note.writeAsStringSync(
        _note(i, linksToPlan: i % (count ~/ linking) == 0),
      );
    }
    await app.start();
    // The index reads the new notes in its own isolate; let it finish, so
    // only the rename is measured.
    await tester.runAsync(app.indexes.idleAll);

    // Baseline: the same interaction, cancelled, so nothing is read. What
    // the test driver's own frames cost on this device and build.
    final _Pauses baseline = _Pauses()..start();
    await app.chooseAction('Plan.md', 'Rename');
    final Finder field = find.descendant(
      of: find.byType(InlineNameField),
      matching: find.byType(EditableText),
    );
    await app.pumpUntilFound(field);
    await tester.enterText(field, 'Roadmap');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await app.pumpUntilGone(find.byType(InlineNameField));
    baseline.stop();
    expect(File(p.join(root, 'Plan.md')).existsSync(), isTrue);

    final _Pauses pauses = _Pauses()..start();
    final Stopwatch rename = Stopwatch()..start();
    await app.renameEntry('Plan.md', 'Roadmap');
    rename.stop();
    final Stopwatch counted = Stopwatch()..start();
    await _pumpUntil(
      tester,
      find.textContaining('$linking links in $linking notes'),
      const Duration(minutes: 5),
    );
    counted.stop();
    final Duration scanPause = pauses.longest;

    final Stopwatch preview = Stopwatch()..start();
    await app.tapWhenShown(find.text('Update links'));
    await _pumpUntil(
      tester,
      find.text('Update $linking links in $linking notes?'),
      const Duration(minutes: 5),
    );
    preview.stop();
    final Stopwatch apply = Stopwatch()..start();
    await app.tapWhenShown(find.text('Update links').last);
    await _pumpUntil(
      tester,
      find.text('Links updated'),
      const Duration(minutes: 5),
    );
    apply.stop();
    pauses.stop();

    int updated = 0;
    for (final FileSystemEntity e in Directory(
      root,
    ).listSync(recursive: true)) {
      if (e is File && e.readAsStringSync().contains('[[Roadmap|the plan]]')) {
        updated++;
      }
    }
    expect(updated, linking);

    final Map<String, Object> report = <String, Object>{
      'platform': Platform.operatingSystem,
      'notes': count + 1,
      'linking': linking,
      'renameMs': rename.elapsedMilliseconds,
      'offerCountedMs': counted.elapsedMilliseconds,
      'previewPlannedMs': preview.elapsedMilliseconds,
      'appliedMs': apply.elapsedMilliseconds,
      'longestUiPauseBaselineMs': baseline.longest.inMilliseconds,
      'longestUiPauseWhileScanningMs': scanPause.inMilliseconds,
      'longestUiPauseOverallMs': pauses.longest.inMilliseconds,
    };
    // ignore: avoid_print
    print('RELOCATION_TIMINGS ${jsonEncode(report)}');

    // The UI isolate stays responsive while the vault is read elsewhere.
    expect(scanPause, lessThan(const Duration(milliseconds: 500)));
    expect(pauses.longest, lessThan(const Duration(seconds: 1)));
    expect(rename.elapsed, lessThan(const Duration(seconds: 30)));
  });
}

/// The longest gap between ticks of a timer on the UI isolate.
final class _Pauses {
  Timer? _timer;
  final Stopwatch _since = Stopwatch();
  Duration longest = Duration.zero;

  void start() {
    _since.start();
    _timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
      if (_since.elapsed > longest) {
        longest = _since.elapsed;
      }
      _since.reset();
    });
  }

  void stop() => _timer?.cancel();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder,
  Duration max,
) async {
  final Stopwatch waited = Stopwatch()..start();
  while (finder.evaluate().isEmpty && waited.elapsed < max) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsWidgets);
}

/// A generated note of a few hundred characters; some link to Plan.
String _note(int i, {required bool linksToPlan}) =>
    '# Note $i\n\n'
    'Some text about topic ${i % 97}, with a link to [[Note ${(i + 1) % 5000}]] '
    'and a few more words so the note is not trivially small.\n\n'
    '${linksToPlan ? 'See [[Plan|the plan]] for details.\n\n' : ''}'
    '- a list item\n- another item with `code`\n';
