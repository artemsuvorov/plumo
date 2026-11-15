# git_android_smoke

M1 spike, not part of the Plumo app. Checks that `git2dart` works in an
Android release build on app-private storage. Results:
`docs/spikes/M1-git2dart-android-smoke.md`.

Run against a connected device or emulator:

```bash
flutter build apk --release
adb install -r build/app/outputs/flutter-apk/app-release.apk
adb shell pm clear io.github.artemsuvorov.git_android_smoke
adb shell am start -n io.github.artemsuvorov.git_android_smoke/.MainActivity
adb logcat -d -s flutter:I | grep PLUMO_GIT_SMOKE
```

Launch it a second time (after `adb shell am force-stop ...`) to check that
the repository reopens after a process restart. The last log line is
`PLUMO_GIT_SMOKE RESULT: PASS` or `... FAIL: <reason>`.
