import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/core/serial_task_queue.dart';

void main() {
  test('runs tasks one at a time in submission order', () async {
    final SerialTaskQueue queue = SerialTaskQueue();
    final List<String> events = <String>[];
    final Completer<void> releaseFirst = Completer<void>();

    final Future<void> first = queue.run(() async {
      events.add('first started');
      await releaseFirst.future;
      events.add('first finished');
    });
    final Future<void> second = queue.run(() async {
      events.add('second started');
    });

    await Future<void>.delayed(Duration.zero);
    expect(events, <String>['first started']);

    releaseFirst.complete();
    await Future.wait(<Future<void>>[first, second]);
    expect(events, <String>[
      'first started',
      'first finished',
      'second started',
    ]);
  });

  test(
    'a failing task reports to its caller and does not block later tasks',
    () async {
      final SerialTaskQueue queue = SerialTaskQueue();

      final Future<int> failing = queue.run<int>(() async {
        throw StateError('boom');
      });
      final Future<int> next = queue.run<int>(() async => 42);

      await expectLater(failing, throwsStateError);
      expect(await next, 42);
    },
  );

  test('returns task results', () async {
    final SerialTaskQueue queue = SerialTaskQueue();
    expect(await queue.run(() async => 'value'), 'value');
  });
}
