# M3.5 spike: split view candidates

A separate Flutter project. None of its dependencies are Plumo dependencies.
Results and the decision are in `docs/spikes/M3.5-split-view.md`.

## What is here

- `lib/candidates.dart`: the same nested layout (left pane beside a top
  and a bottom pane) built two ways, with the ratios a layout file would
  store.
  - Candidate A: `multi_split_view` 3.6.2.
  - Candidate B: `lib/custom_split.dart`, a two-way split written for
    Plumo, nested.
- `test/checks.dart`: the checks, run on the host by
  `test/candidates_test.dart` and on a device by
  `integration_test/candidates_test.dart`.
- `lib/main.dart`: shows candidate B, or A with
  `--dart-define=CANDIDATE=A`, to try by hand.

## Running

```
flutter test
flutter test integration_test -d windows
flutter test integration_test -d emulator-5554
```
