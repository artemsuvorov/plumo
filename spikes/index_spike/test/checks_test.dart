import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:index_spike/checks.dart';

void main() {
  test('every check passes on the host', () async {
    final Directory work = Directory.systemTemp.createTempSync('index_spike');
    final Map<String, Object?> report = await runSpike(
      work,
      benchmarkNotes: 500,
    );
    for (final Object? check in report['checks']! as List<Object?>) {
      // ignore: avoid_print
      print(check);
      final Map<String, Object?> c = check! as Map<String, Object?>;
      expect(c['ok'], isTrue, reason: '${c['name']}: ${c['detail']}');
    }
    // ignore: avoid_print
    print(report['benchmark']);
    work.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
