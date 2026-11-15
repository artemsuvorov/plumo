# M3.0 spike: Markdown rendering and editing candidates

A separate Flutter project. None of its dependencies are Plumo dependencies.
Results and the decision are in `docs/spikes/M3-markdown-rendering-and-editing.md`.

## What is here

- `lib/model.dart`: an app-owned document model and an adapter over `package:markdown`, with a wiki-link syntax and an index extraction (headings, links, wiki links, tags) from the same parse.
- `lib/reading_view.dart`: Reading mode drawn by our own widgets from that model.
- `lib/styled_controller.dart`: the standard text field with a styling controller (D-14 option 1).
- `lib/main.dart`: a four-tab harness that also shows `flutter_markdown_plus` and `live_markdown_editor` over the same text.
- `test/checks.dart`: the checks, run on the host by `test/candidates_test.dart` and on a device by `integration_test/spike_test.dart`. Lines starting with `OBS` are recorded observations.

## Running

```
flutter test
flutter test integration_test -d emulator-5554
```

### Windows needs a local patch

`live_markdown_editor` 0.11.0 depends on the plugin `native_adaptive_toolbox` 0.1.0, which does not build on Windows as published. To run the spike on Windows, copy that plugin from the pub cache to `.patched/native_adaptive_toolbox` and:

1. In `windows/CMakeLists.txt`, link `flutter_wrapper_plugin` as well as `flutter`, and export `windows/include` as the interface include directory.
2. Add `windows/include/native_adaptive_toolbox/native_adaptive_toolbox_plugin.h` declaring the C function `NativeAdaptiveToolboxPluginRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef)`.
3. Change that function in the `.cpp` to take the C registrar and obtain the C++ registrar through `flutter::PluginRegistrarManager`.

Then create `pubspec_overrides.yaml`:

```yaml
dependency_overrides:
  native_adaptive_toolbox:
    path: .patched/native_adaptive_toolbox
```

Both `.patched/` and `pubspec_overrides.yaml` are ignored by Git on purpose: the patch is a way to finish the evaluation, not something to ship.

```
flutter test integration_test -d windows --plain-name "Large note"
```

Run the Windows groups by name: the whole suite stops at the live editor's mode-switching check (see the results document).
