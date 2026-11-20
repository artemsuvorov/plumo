import 'dart:io';
import 'dart:math';

/// Suffix of the temporary file used while replacing a file. It does not end
/// in `.md`, so an interrupted write never looks like a note.
const String atomicWriteTempSuffix = '.plumo-tmp';

final Random _random = Random.secure();

/// Makes what was written to an open file durable: `fsync` on Android,
/// `FlushFileBuffers` on Windows. Replaceable only so tests can make it
/// fail.
typedef FileFlush = Future<void> Function(RandomAccessFile file);

Future<void> _flush(RandomAccessFile file) => file.flush();

/// Writes [bytes] to [target] so that readers see either the old content or
/// the complete new content, never a partial file.
///
/// The data is written and flushed to a temporary file in the same directory,
/// then renamed over [target]. The rename happens only after the flush and
/// the close succeeded. If anything fails, the temporary file is removed and
/// [target] keeps its previous content.
Future<void> writeFileAtomically(
  File target,
  List<int> bytes, {
  FileFlush flush = _flush,
}) async {
  final String token = _random.nextInt(1 << 32).toRadixString(16);
  final File temp = File('${target.path}.$token$atomicWriteTempSuffix');
  try {
    final RandomAccessFile file = await temp.open(mode: FileMode.write);
    try {
      await file.writeFrom(bytes);
      await flush(file);
    } finally {
      await file.close();
    }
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
