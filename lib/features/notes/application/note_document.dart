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

  /// The file was changed or deleted by something else while this note had
  /// unsaved edits. Nothing is written until the user chooses
  /// [NoteDocument.keepMine] or [NoteDocument.loadFromDisk].
  changedOnDisk,

  /// The note no longer exists and the document is finished.
  gone,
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
///
/// The document remembers the exact bytes it last loaded or saved. Before
/// each save it compares them with the file, so a change made by another
/// program is not overwritten unnoticed (see "External changes" in the same
/// document, including the limits of this check).
/// Merges a note's unsaved text with what sync wrote: [base] is the file
/// as the note last loaded or saved it, [mine] the unsaved text as bytes,
/// [disk] the file now. The merged bytes, or null when the user must
/// choose. Plumo passes the sync merge engine's three-way merge.
typedef NoteMerge = Uint8List? Function(
  Uint8List base,
  Uint8List mine,
  Uint8List disk,
);

class NoteDocument {
  NoteDocument._(
    this._storage,
    this._path,
    DecodedNote decoded,
    this._diskBytes,
    this.saveDelay,
  ) : _text = decoded.text,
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
    return NoteDocument._(storage, path, decoded, bytes, saveDelay);
  }

  final SerializedVaultStorage _storage;
  VaultPath _path;

  /// How long after the last edit the autosave runs.
  final Duration saveDelay;

  String _text;
  String _savedText;
  NoteTextFormat _format;

  /// The file's content as this document last read or wrote it.
  Uint8List _diskBytes;

  SaveState _state = SaveState.clean;
  String? _failureMessage;
  bool _diskVersionMissing = false;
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

  /// Why the last save or load failed, when there is something to explain.
  String? get failureMessage => _failureMessage;

  /// While [state] is [SaveState.changedOnDisk]: whether the file was
  /// deleted rather than changed.
  bool get diskVersionMissing => _diskVersionMissing;

  /// Whether [text] differs from what is known to be on disk.
  bool get hasUnsavedChanges => _text != _savedText;

  /// Fires after [state] or [text] changed.
  Stream<void> get changes => _changes.stream;

  bool get _waitingForChoice => _state == SaveState.changedOnDisk;

  /// Records the editor's current text and schedules the autosave.
  void edit(String text) {
    if (_closed || text == _text) {
      return;
    }
    _text = text;
    if (_inFlight != null || _waitingForChoice) {
      // A running save decides what happens next when it completes; while
      // the user has not chosen a version, nothing is saved.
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
      if (_waitingForChoice) {
        return false;
      }
      if (!hasUnsavedChanges) {
        return true;
      }
      await _start(_save());
      if (_state == SaveState.failed) {
        return false;
      }
    }
    return !hasUnsavedChanges;
  }

  /// Resolves [SaveState.changedOnDisk] in favor of the editor: writes
  /// [text] over the file, or creates the file again if it was deleted. The
  /// version on disk is discarded.
  Future<void> keepMine() async {
    if (_closed || !_waitingForChoice || _inFlight != null) {
      return;
    }
    await _start(_save(overwriteDiskVersion: true));
  }

  /// Resolves [SaveState.changedOnDisk] in favor of the file: replaces
  /// [text] with the file's content and discards the unsaved edits.
  ///
  /// If the file was deleted, the document becomes [SaveState.gone]. If the
  /// file cannot be read as UTF-8 text, nothing changes and
  /// [failureMessage] says why.
  Future<void> loadFromDisk() async {
    if (_closed || !_waitingForChoice || _inFlight != null) {
      return;
    }
    await _start(_loadFromDisk());
  }

  /// Compares the file with what this document knows, for moments when it
  /// may have changed unnoticed, such as the app being resumed.
  ///
  /// A changed file is loaded silently when there are no unsaved edits;
  /// otherwise the document becomes [SaveState.changedOnDisk].
  Future<void> checkDisk() async {
    if (_closed || _waitingForChoice || _inFlight != null) {
      return;
    }
    await _start(_checkDisk());
  }

  /// After sync changed this note's file (doc 16, "Editing during sync").
  /// Without unsaved edits, the new file is loaded, as by [checkDisk]. With
  /// unsaved edits, they go through [merge] with the file as it was (the
  /// base) and as sync left it, never through the keep-mine or
  /// load-from-disk choice, which would discard a side: a clean merge
  /// becomes the text, still unsaved, and autosave writes it. Only when
  /// [merge] gives no result does the document wait for the user's choice,
  /// as [checkDisk] does.
  Future<void> mergeWithDisk(NoteMerge merge) async {
    if (_closed || _waitingForChoice || _inFlight != null) {
      return;
    }
    await _start(_mergeWithDisk(merge));
  }

  Future<void> _mergeWithDisk(NoteMerge merge) async {
    if (!hasUnsavedChanges) {
      return _checkDisk();
    }
    final Uint8List? current;
    try {
      current = await _readIfPresent(_storage);
    } on StorageFailure {
      return;
    }
    if (_closed || (current != null && _sameBytes(current, _diskBytes))) {
      return;
    }
    if (current != null) {
      final Uint8List? merged = merge(
        _diskBytes,
        encodeNote(_text, _format),
        current,
      );
      if (merged != null) {
        final DecodedNote mergedNote;
        final DecodedNote onDisk;
        try {
          mergedNote = decodeNote(merged);
          onDisk = decodeNote(current);
        } on FormatException {
          return _checkDisk();
        }
        _diskBytes = current;
        _savedText = onDisk.text;
        _format = onDisk.format;
        _text = mergedNote.text;
        _failureMessage = null;
        _everSaved = false;
        if (hasUnsavedChanges) {
          _set(SaveState.dirty);
          _schedule();
        } else {
          _set(SaveState.clean);
        }
        return;
      }
    }
    return _checkDisk();
  }

  /// Continues this document at [path] after its file was renamed or moved
  /// (possibly as part of a folder). Called by the note service inside the
  /// same exclusive step as the move, so no save can run in between and
  /// write to the old path.
  void retarget(VaultPath path) {
    _path = path;
    if (!_closed) {
      _changes.add(null);
    }
  }

  /// Ends this document because its file was deleted through the app.
  /// Pending and later saves are dropped, so the file is not recreated.
  void markGone() {
    if (!_closed) {
      _finish();
    }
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
      if (!_closed &&
          _inFlight == null &&
          !_waitingForChoice &&
          hasUnsavedChanges) {
        unawaited(_start(_save()));
      }
    });
  }

  /// Marks [operation] as the one disk operation in flight for this note.
  Future<void> _start(Future<void> operation) {
    final Future<void> tracked = operation.whenComplete(() {
      _inFlight = null;
      _resumeAutosave();
    });
    _inFlight = tracked;
    return tracked;
  }

  /// Edits made while an operation ran were only recorded; schedule their
  /// save now. A failed save is not rescheduled here, or it would retry in
  /// a loop; the next edit or [flush] retries it.
  void _resumeAutosave() {
    if (_closed ||
        _waitingForChoice ||
        _state == SaveState.failed ||
        !hasUnsavedChanges) {
      return;
    }
    if (_state != SaveState.dirty) {
      _set(SaveState.dirty);
    }
    if (!(_timer?.isActive ?? false)) {
      _schedule();
    }
  }

  Future<void> _save({bool overwriteDiskVersion = false}) async {
    _timer?.cancel();
    final String text = _text;
    final Uint8List bytes = encodeNote(text, _format);
    _set(SaveState.saving);
    final bool written;
    try {
      // One exclusive step: no other write of this app can change the file
      // between the comparison and the replace. Other programs still can.
      written = await _storage.barrier((VaultStorage disk) async {
        if (_closed) {
          return false;
        }
        if (!overwriteDiskVersion) {
          final Uint8List? current = await _readIfPresent(disk);
          if (current == null || !_sameBytes(current, _diskBytes)) {
            if (current != null && _sameBytes(current, bytes)) {
              // Someone else wrote exactly what we were about to write.
              return true;
            }
            _diskVersionMissing = current == null;
            return false;
          }
        }
        await disk.writeBytes(_path, bytes);
        return true;
      });
    } on StorageFailure catch (failure) {
      if (!_closed) {
        _failureMessage = failure.message;
        _set(SaveState.failed);
      }
      return;
    }
    if (_closed) {
      // Disposed or deleted while the save waited in the queue.
      return;
    }
    _failureMessage = null;
    if (!written) {
      _set(SaveState.changedOnDisk);
      return;
    }
    _diskBytes = bytes;
    _savedText = text;
    _everSaved = true;
    _settle();
  }

  Future<void> _loadFromDisk() async {
    final Uint8List? current;
    try {
      current = await _readIfPresent(_storage);
    } on StorageFailure catch (failure) {
      _failureMessage = failure.message;
      _set(SaveState.changedOnDisk);
      return;
    }
    if (current == null) {
      _finish();
      return;
    }
    if (!_adopt(current)) {
      _failureMessage = InvalidTextEncoding(_path).message;
      _set(SaveState.changedOnDisk);
    }
  }

  Future<void> _checkDisk() async {
    final Uint8List? current;
    try {
      current = await _readIfPresent(_storage);
    } on StorageFailure {
      // Not being able to look is not a change. If the file is really
      // unreachable, the next save reports it.
      return;
    }
    if (_closed || (current != null && _sameBytes(current, _diskBytes))) {
      return;
    }
    if (current != null && !hasUnsavedChanges && _adopt(current)) {
      return;
    }
    _timer?.cancel();
    _diskVersionMissing = current == null;
    _failureMessage = null;
    _set(SaveState.changedOnDisk);
  }

  /// Makes [bytes] the document's content. Returns false, changing nothing,
  /// when they are not valid UTF-8.
  bool _adopt(Uint8List bytes) {
    final DecodedNote decoded;
    try {
      decoded = decodeNote(bytes);
    } on FormatException {
      return false;
    }
    _timer?.cancel();
    _diskBytes = bytes;
    _text = decoded.text;
    _savedText = decoded.text;
    _format = decoded.format;
    _failureMessage = null;
    _everSaved = false;
    _set(SaveState.clean);
    return true;
  }

  /// After a successful write. If the text was edited meanwhile,
  /// [_resumeAutosave] takes over when the operation completes.
  void _settle() {
    if (!_closed && !hasUnsavedChanges) {
      _set(SaveState.saved);
    }
  }

  void _finish() {
    _timer?.cancel();
    _set(SaveState.gone);
    _closed = true;
  }

  Future<Uint8List?> _readIfPresent(VaultStorage storage) async {
    try {
      return await storage.readBytes(_path);
    } on EntryNotFound {
      return null;
    }
  }

  void _set(SaveState state) {
    _state = state;
    if (!_closed) {
      _changes.add(null);
    }
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}
