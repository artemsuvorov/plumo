import '../../vaults/domain/vault_path.dart';

/// Extension of every note file.
const String noteExtension = '.md';

/// Title of a note created without asking for one.
const String untitledNoteTitle = 'Untitled';

/// Name of a folder created without asking for one.
const String untitledFolderName = 'New folder';

/// A name the user typed that cannot be used for a note or folder.
final class InvalidEntryName implements Exception {
  const InvalidEntryName(this.message);

  /// A sentence that can be shown to the user.
  final String message;

  @override
  String toString() => 'InvalidEntryName: $message';
}

/// The file name of a note titled [title]: the trimmed title plus `.md`.
/// A title that already ends in `.md` does not get a second extension.
///
/// The rules are the same on every platform (see "Note and folder names" in
/// `docs/05-domain-and-filesystem.md`), so a name accepted on Android is
/// also storable on Windows. Throws [InvalidEntryName].
String noteFileNameFor(String title) {
  String stem = title.trim();
  if (stem.toLowerCase().endsWith(noteExtension)) {
    stem = stem.substring(0, stem.length - noteExtension.length).trimRight();
  }
  _check(stem);
  final String fileName = '$stem$noteExtension';
  _checkPortable(fileName);
  return fileName;
}

/// The validated, trimmed name of a folder. Throws [InvalidEntryName].
String folderNameFor(String name) {
  final String trimmed = name.trim();
  _check(trimmed);
  return trimmed;
}

/// The title shown for a note file: its name without the `.md` extension.
String noteTitleOf(VaultPath note) {
  final String name = note.name;
  return note.extension == noteExtension
      ? name.substring(0, name.length - noteExtension.length)
      : name;
}

/// Whether two names would be the same entry on a case-insensitive
/// filesystem. Such siblings are not allowed anywhere, so a vault stays
/// portable to Windows.
bool sameNameIgnoringCase(String a, String b) =>
    a.toLowerCase() == b.toLowerCase();

void _check(String name) {
  if (name.isEmpty) {
    throw const InvalidEntryName('Enter a name.');
  }
  if (name.startsWith('.')) {
    throw const InvalidEntryName('The name must not start with a dot.');
  }
  _checkPortable(name);
}

void _checkPortable(String name) {
  final String? problem = VaultPath.segmentProblem(name);
  if (problem != null) {
    throw InvalidEntryName('The name $problem.');
  }
}
