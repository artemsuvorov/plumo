/// How a note is shown. All three are views of the same open document and
/// the same text; choosing one never changes the note.
enum EditorMode {
  /// The raw Markdown, every character plain to see.
  source('Source'),

  /// Editable text with formatting shown inline and syntax markers faded.
  livePreview('Live Preview'),

  /// The rendered note, read-only.
  reading('Reading');

  const EditorMode(this.label);

  final String label;

  bool get isEditing => this != EditorMode.reading;
}
