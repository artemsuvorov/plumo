// M5 spike: Git backend for Plumo sync. Not part of the Plumo app.
//
// The checks live in test/ (and, from slice 4, in on-device probes started
// from here). See README.md and docs/spikes/M5-git-backend.md.

import 'package:material_ui/material_ui.dart';

void main() {
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('Plumo M5 Git backend spike'))),
    ),
  );
}
