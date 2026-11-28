/// What M6 synchronizes: Markdown notes and `.plumo/` metadata, nothing
/// else (owner, 2026-11-22). Every other file stays local and is shown as
/// not synced until attachment sync (M10).
library;

import '../../vaults/domain/vault_path.dart';

/// Whether the vault-relative [path] (with `/` separators) is synced:
/// anything under `.plumo/`, or a Markdown note outside hidden folders.
/// A name Plumo cannot address portably is never synced.
bool isSyncedPath(String path) {
  final List<String> segments = path.split('/');
  for (final String s in segments) {
    if (VaultPath.segmentProblem(s) != null) {
      return false;
    }
  }
  if (segments.first == '.plumo') {
    return segments.length > 1;
  }
  if (segments.any((String s) => s.startsWith('.'))) {
    return false;
  }
  return segments.last.toLowerCase().endsWith('.md');
}
