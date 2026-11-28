#!/usr/bin/env bash
# Runs the on-device Git network tests in integration_test_network/ on one
# device (M6, slice 2):
#
#   tools/run_network_integration_tests.sh emulator-5554
#   tools/run_network_integration_tests.sh windows
#
# They run through `flutter drive --debug --no-enable-dart-profiling`, not
# `flutter test`: in a debug build on Android the Dart VM's sampling
# profiler interrupts libgit2's socket calls, and every network attempt
# fails at once with EINTR. Release builds have no profiler and are
# validated separately; profile builds with sampling on are not used.
set -euo pipefail

device="${1:?usage: $0 <device id>}"
cd "$(dirname "$0")/.."

status=0
for target in integration_test_network/*_test.dart; do
  echo "== $target on $device"
  if ! flutter drive --debug --no-enable-dart-profiling \
      --driver=test_driver/integration_test.dart \
      --target="$target" -d "$device"; then
    status=1
  fi
done
exit "$status"
