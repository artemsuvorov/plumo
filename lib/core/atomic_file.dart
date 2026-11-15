import 'dart:io';
import 'dart:math';

/// Suffix of the temporary file used while replacing a file. It does not end
/// in `.md`, so an interrupted write never looks like a note.
const String atomicWriteTempSuffix = '.plumo-tmp';

final Random _random = Random.secure();

/// Writes [bytes] to [target] so that readers see either the old content or
/// the complete new content, never a partial file.
///
/// The data is written and flushed to a temporary file in the same directory,
/// then renamed over [target]. If anything fails, the temporary file is
/// removed and [target] keeps its previous content.
Future<void> writeFileAtomically(File target, List<int> bytes) async {
  final String token = _random.nextInt(1 << 32).toRadixString(16);
  final File temp = File('${target.path}.$token$atomicWriteTempSuffix');
  try {
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(target.path);
  } catch (_) {
    try {
      if (await temp.exists()) {
        await temp.delete();
      }
    } on FileSystemException {
      // Keep the original error; a leftover temp file is harmless.
    }
    rethrow;
  }
}
