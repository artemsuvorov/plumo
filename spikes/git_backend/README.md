# git_backend

M5 spike, not part of the Plumo app. Evaluates a Git backend for Plumo's
sync against the plan under "M5" in `docs/09-milestones.md`. Results:
`docs/spikes/M5-git-backend.md`.

The spike depends on Plumo through a path dependency, so it can apply
merged contents through Plumo's own storage. Plumo never depends on the
spike, and Plumo's `pubspec.yaml` gets no Git package until an ADR accepts
one.

Tests:

```bash
flutter test
```

Credentials for the remote tests (slice 4 onward) come from the environment
or from `spikes/git_backend/.secrets.local` (git-ignored); never commit them.

## Slice 4: remote checks

`.secrets.local` (or environment variables of the same names):

```text
PLUMO_M5_REPO_URL=https://github.com/<owner>/<private test repository>.git
PLUMO_M5_USER=<GitHub user name>
PLUMO_M5_TOKEN=<fine-grained token: that repository only, Contents read and write>
PLUMO_M5_TOKEN_REVOKED=<optional: a token that has been revoked>
PLUMO_M5_TOKEN_EXPIRED=<optional: a token that has expired>
```

Windows host:

```bash
PLUMO_M5_NETWORK=1 flutter test test/remote_public_test.dart   # no account
flutter test test/remote_private_test.dart                     # needs the secrets
```

Android device (a physical arm64 device is mandatory for the slice). Put the
secrets into the test app's private files folder, run, and the test deletes
the file when it ends:

```bash
flutter test integration_test/remote_test.dart -d <device>   # installs the app
adb -s <device> shell run-as io.github.artemsuvorov.git_backend sh -c "cat > files/m5.secrets" < .secrets.local
flutter test integration_test/remote_test.dart -d <device>
```

The private checks use a disposable branch `m5-spike/<backend>-<random>`
and delete it at the end; other branches of the repository are untouched.

## ARM64 release probe (emulator translation)

M5 validates ARM64 on an x86_64 emulator image with ARM64 translation
(`ro.dalvik.vm.native.bridge=libndk_translation.so`). The APK must carry
ARM64 code only, or Android installs the x86_64 libraries instead:

```bash
PLUMO_ABI=arm64-v8a flutter build apk --release --target-platform android-arm64 -t lib/main_probe.dart
adb -s <emulator> install -r build/app/outputs/flutter-apk/app-release.apk
adb -s <emulator> shell dumpsys package io.github.artemsuvorov.git_backend | grep primaryCpuAbi   # arm64-v8a
# optional, for the private-repository checks (the probe deletes it on read):
adb -s <emulator> push .secrets.local /sdcard/Android/data/io.github.artemsuvorov.git_backend/files/m5.secrets
adb -s <emulator> logcat -c
adb -s <emulator> shell am start -n io.github.artemsuvorov.git_backend/.MainActivity
adb -s <emulator> logcat -d -s flutter:I | grep PLUMO_M5_PROBE
```

A physical arm64 device is a pre-release check (M8), not part of M5.
