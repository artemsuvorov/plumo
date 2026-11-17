import 'vault_storage.dart';

/// The entries the app shows of a folder: folders and `.md` files, folders
/// first, then by name ignoring case. Hidden entries (starting with `.`)
/// are left out. The browser, the workspace tree, and title search use the
/// same rule.
List<VaultEntry> visibleEntries(List<VaultEntry> entries) {
  final List<VaultEntry> visible = entries
      .where(
        (VaultEntry e) =>
            !e.path.name.startsWith('.') &&
            (e.isDirectory || e.path.extension == '.md'),
      )
      .toList();
  visible.sort((VaultEntry a, VaultEntry b) {
    if (a.isDirectory != b.isDirectory) {
      return a.isDirectory ? -1 : 1;
    }
    final int byName = a.path.name.toLowerCase().compareTo(
      b.path.name.toLowerCase(),
    );
    return byName != 0 ? byName : a.path.name.compareTo(b.path.name);
  });
  return visible;
}
