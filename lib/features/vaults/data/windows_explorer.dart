import 'dart:io';

/// Shows [path] selected in Windows Explorer, in a window of its own.
///
/// Explorer's exit code is 1 even when it worked, so it is not checked;
/// a [ProcessException] means Explorer could not be started.
Future<void> showInExplorer(String path) async {
  await Process.start('explorer.exe', <String>[
    '/select,',
    path,
  ], mode: ProcessStartMode.detached);
}
