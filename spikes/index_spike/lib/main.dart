import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'checks.dart';

/// Runs the spike once at start-up and shows the report. The report is
/// also written to `index_spike_report.json` in the app support directory
/// and printed with a `SPIKE` prefix, which reaches logcat in a release
/// build on Android.
void main() => runApp(const SpikeApp());

const int _notes = int.fromEnvironment('NOTES', defaultValue: 5000);

class SpikeApp extends StatefulWidget {
  const SpikeApp({super.key});

  @override
  State<SpikeApp> createState() => _SpikeAppState();
}

class _SpikeAppState extends State<SpikeApp> {
  String _text = 'Running the index spike on $_notes notes...';

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    String text;
    try {
      final Directory support = await getApplicationSupportDirectory();
      final Map<String, Object?> report = await runSpike(
        Directory(p.join(support.path, 'spike_work')),
        benchmarkNotes: _notes,
      );
      report['mode'] = const bool.fromEnvironment('dart.vm.product')
          ? 'release'
          : 'debug';
      text = const JsonEncoder.withIndent('  ').convert(report);
      final File out = File(p.join(support.path, 'index_spike_report.json'));
      out.writeAsStringSync(text);
      text = '${out.path}\n\n$text';
    } catch (error, stack) {
      text = 'FAILED: $error\n$stack';
    }
    for (final String line in const LineSplitter().convert(text)) {
      // ignore: avoid_print
      print('SPIKE $line');
    }
    // ignore: avoid_print
    print('SPIKE DONE');
    if (mounted) {
      setState(() => _text = text);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              _text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
      ),
    );
  }
}
