import 'dart:async';
import 'dart:typed_data';

import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/note_text_format.dart';

/// Whether an open note's text has reached the disk.
enum SaveState {
  /// Loaded and not edited. Nothing has been written.
  clean,

  /// Edited; a save is scheduled.
  dirty,

  /// A save is running.
  saving,

  /// Every edit is on disk.
  saved,

  /// The last save failed. The text is kept in memory; see
  /// [NoteDocument.failureMessage].
  failed,
}

/// One open note: its text in memory and the autosave that writes it.
///
/// Autosave is the primary way edits reach the disk (see "Autosave" in
/// `docs/05-domain-and-filesystem.md`): [edit] schedules a save that runs
/// [saveDelay] after the last edit. Only one save runs at a time, and edits
/// made meanwhile are saved afterwards. [flush] saves immediately and is
/// what lifecycle events call; it is best-effort by nature, because the
/// process may be killed before it completes.
///
/// A note that was never edited is never written.
class NoteDocument {
  NoteDocument._(this._storage, this._path, DecodedNote decoded, this.saveDelay)
    : _text = decoded.text,
      _savedText = decoded.text,
      _format = decoded.format;

  static const Duration defaultSaveDelay = Duration(milliseconds: 800);

  /// Reads the note at [path].
  ///
  /// Throws [InvalidTextEncoding] when the file is not valid UTF-8 (it is
  /// left untouched), and other [StorageFailure]s when it cannot be read.
  static Future<NoteDocument> load(
    SerializedVaultStorage storage,
    VaultPath path, {
    Duration saveDelay = defaultSaveDelay,
  }) async {
    final Uint8List bytes = await storage.readBytes(path);
    final DecodedNote decoded;
    try {
      decoded = decodeNote(bytes);
    } on FormatException {
      throw InvalidTextEncoding(path);
    }
    return NoteDocument._(storage, path, decoded, saveDelay);
  }

  final SerializedVaultStorage _storage;
  final VaultPath _path;
  final NoteTextFormat _format;

  /// How long after the last edit the autosave runs.
  final Duration saveDelay;

  String _text;
  String _savedText;
  SaveState _state = SaveState.clean;
  String? _failureMessage;
  bool _everSaved = false;
  bool _closed = false;
  Timer? _timer;
  Future<void>? _inFlight;
  final StreamController<void> _changes = StreamController<void>.broadcast(
    sync: true,
  );

  VaultPath get path => _path;

  /// The text as the editor shows it.
  String get text => _text;

  SaveState get state => _state;

  /// Why the last save failed, while [state] is [SaveState.failed].
  String? get failureMessage => _failureMessage;

  /// Whether [text] differs from what is known to be on disk.
  bool get hasUnsavedChanges => _text != _savedText;

  /// Fires after [state] or [text] changed.
  Stream<void> get changes => _changes.stream;

  /// Records the editor's current text and schedules the autosave.
  void edit(String text) {
    if (_closed || text == _text) {
      return;
    }
    _text = text;
    if (_inFlight != null) {
      // The running save decides what happens next when it completes.
      return;
    }
    if (!hasUnsavedChanges) {
      // Back to what is on disk, for example after an undo.
      _timer?.cancel();
      _set(_everSaved ? SaveState.saved : SaveState.clean);
      return;
    }
    _set(SaveState.dirty);
    _schedule();
  }

  /// Saves now instead of waiting for the autosave delay, and retries a
  /// failed save. Completes with true when nothing is left unsaved.
  Future<bool> flush() async {
    while (!_closed) {
      _timer?.cancel();
      final Future<void>? running = _inFlight;
      if (running != null) {
        await running;
        continue;
      }
      if (!hasUnsavedChanges) {
        return true;
      }
      await _startSave();
      if (_state == SaveState.failed) {
        return false;
      }
    }
    return !hasUnsavedChanges;
  }

  /// Stops the autosave and releases the document. Unsaved text is dropped,
  /// so callers [flush] first.
  void dispose() {
    _closed = true;
    _timer?.cancel();
    unawaited(_changes.close());
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(saveDelay, () {
      if (!_closed && _inFlight == null && hasUnsavedChanges) {
        unawaited(_startSave());
      }
    });
  }

  Future<void> _startSave() {
    final Future<void> save = _save();
    _inFlight = save;
    return save;
  }

  Future<void> _save() async {
    final String text = _text;
    _set(SaveState.saving);
    try {
      await _storage.writeBytes(_path, encodeNote(text, _format));
    } on StorageFailure catch (failure) {
      _failureMessage = failure.message;
      _set(SaveState.failed);
      return;
    } finally {
      _inFlight = null;
    }
    _savedText = text;
    _everSaved = true;
    _failureMessage = null;
    if (_closed) {
      return;
    }
    if (hasUnsavedChanges) {
      // Edited while the save ran.
      _set(SaveState.dirty);
      _schedule();
    } else {
      _set(SaveState.saved);
    }
  }

  void _set(SaveState state) {
    _state = state;
    if (!_closed) {
      _changes.add(null);
    }
  }
}
