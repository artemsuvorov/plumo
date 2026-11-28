import 'dart:async';
import 'dart:io';

import 'support/patched_libgit2.dart';

/// Runs before every test file under `test/`. On Windows, Plumo's patched
/// libgit2 is loaded first, so that git2dart uses it as the app does
/// (native/libgit2-windows/README.md).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  if (Platform.isWindows) {
    loadPatchedLibgit2();
  }
  await testMain();
}
