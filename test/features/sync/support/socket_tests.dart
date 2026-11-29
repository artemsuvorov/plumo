import 'dart:io';

/// Skips a test that sends Git traffic over a socket when it runs on Linux
/// (CI, 2026-11-30). Under `flutter test` the Dart VM's sampling profiler
/// is on, and on Linux, as on Android, its signals interrupt libgit2's
/// blocking socket calls with EINTR ("Interrupted system call"), at
/// random, so these tests would pass or fail for the wrong reason
/// (doc 10, "Git network tests on a device"). Linux is not a Plumo target
/// platform. These tests run in CI's Windows job, and the same transport
/// is checked on Android without the profiler by
/// `integration_test_network/`.
final String? skipSocketsOnLinux = Platform.isLinux
    ? 'libgit2 socket calls are interrupted (EINTR) by the profiler of '
          'flutter test on Linux; run on Windows and on Android without it'
    : null;
