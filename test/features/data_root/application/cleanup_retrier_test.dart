import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/data_root/application/cleanup_retrier.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';

void main() {
  /// A retrier whose attempts answer [results] in turn, recording when
  /// each was made.
  ({CleanupRetrier retrier, List<Duration> at, List<CleanupAttempt> ended})
  make(FakeAsync async, List<CleanupAttempt> results, {bool Function()? busy}) {
    final List<Duration> at = <Duration>[];
    final List<CleanupAttempt> ended = <CleanupAttempt>[];
    int next = 0;
    final CleanupRetrier retrier = CleanupRetrier(
      attempt: () async {
        at.add(async.elapsed);
        final CleanupAttempt result =
            results[next < results.length ? next : results.length - 1];
        next++;
        return result;
      },
      first: const Duration(seconds: 30),
      longest: const Duration(minutes: 4),
      isBusy: busy,
      onFinished: ended.add,
    );
    return (retrier: retrier, at: at, ended: ended);
  }

  test('waits longer after each failed attempt, up to the longest', () {
    fakeAsync((FakeAsync async) {
      final r = make(async, <CleanupAttempt>[CleanupAttempt.pending]);
      r.retrier.start();
      async.elapse(const Duration(minutes: 20));
      final List<Duration> gaps = <Duration>[
        r.at.first,
        for (int i = 1; i < r.at.length; i++) r.at[i] - r.at[i - 1],
      ];
      expect(gaps.take(6), <Duration>[
        const Duration(seconds: 30),
        const Duration(minutes: 1),
        const Duration(minutes: 2),
        const Duration(minutes: 4),
        const Duration(minutes: 4),
        const Duration(minutes: 4),
      ]);
      expect(r.ended, isEmpty, reason: 'never given up');
      expect(r.retrier.finished, isFalse);
      r.retrier.stop();
    });
  });

  test('stops once the cleanup is done, and says so once', () {
    fakeAsync((FakeAsync async) {
      final r = make(async, <CleanupAttempt>[
        CleanupAttempt.pending,
        CleanupAttempt.pending,
        CleanupAttempt.done,
      ]);
      r.retrier.start();
      async.elapse(const Duration(hours: 1));
      expect(r.at, hasLength(3));
      expect(r.ended, <CleanupAttempt>[CleanupAttempt.done]);
      expect(r.retrier.finished, isTrue);
      expect(r.retrier.nextWait, isNull);
    });
  });

  test('an old folder left as it is ends the retries, and is reported', () {
    fakeAsync((FakeAsync async) {
      final r = make(async, <CleanupAttempt>[CleanupAttempt.oldFolderLeft]);
      r.retrier.start();
      async.elapse(const Duration(hours: 1));
      expect(r.ended, <CleanupAttempt>[CleanupAttempt.oldFolderLeft]);
    });
  });

  test('waits while Plumo is busy, without counting it as an attempt', () {
    fakeAsync((FakeAsync async) {
      bool busy = true;
      final r = make(async, <CleanupAttempt>[
        CleanupAttempt.done,
      ], busy: () => busy);
      r.retrier.start();
      async.elapse(const Duration(minutes: 3));
      expect(r.at, isEmpty);
      busy = false;
      // Checked again soon, not after the next full wait.
      async.elapse(const Duration(seconds: 15));
      expect(r.at, hasLength(1));
      expect(r.ended, <CleanupAttempt>[CleanupAttempt.done]);
    });
  });

  test('a failing attempt is retried like a pending one', () {
    fakeAsync((FakeAsync async) {
      int calls = 0;
      final CleanupRetrier retrier = CleanupRetrier(
        attempt: () async {
          calls++;
          if (calls < 3) {
            throw StateError('drive gone');
          }
          return CleanupAttempt.done;
        },
        first: const Duration(seconds: 1),
      );
      retrier.start();
      async.elapse(const Duration(minutes: 1));
      expect(calls, 3);
      expect(retrier.finished, isTrue);
    });
  });

  test('stopping cancels what is scheduled', () {
    fakeAsync((FakeAsync async) {
      final r = make(async, <CleanupAttempt>[CleanupAttempt.pending]);
      r.retrier.start();
      async.elapse(const Duration(minutes: 2));
      final int made = r.at.length;
      r.retrier.stop();
      async.elapse(const Duration(hours: 2));
      expect(r.at, hasLength(made));
      r.retrier.start();
      async.elapse(const Duration(hours: 1));
      expect(r.at, hasLength(made), reason: 'a stopped retrier stays so');
    });
  });
}
