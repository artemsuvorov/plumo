// M5 slice 2: the local-operation matrix. Every backend runs the same steps
// on a fresh repository it creates itself; `Expect` steps hold the states
// real Git reports (checked by running the same steps with command-line Git,
// see test/local_matrix_test.dart).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'local_backend.dart';

sealed class Step {
  const Step();
}

/// Writes [bytes] to [path] in the working tree, creating folders.
final class Write extends Step {
  Write(this.path, List<int> bytes) : bytes = Uint8List.fromList(bytes);
  Write.text(this.path, String text)
    : bytes = Uint8List.fromList(utf8.encode(text));
  final String path;
  final Uint8List bytes;
}

final class Delete extends Step {
  const Delete(this.path);
  final String path;
}

/// Renames in the working tree only, as another program (or Plumo) would.
final class Rename extends Step {
  const Rename(this.from, this.to);
  final String from;
  final String to;
}

final class Stage extends Step {
  const Stage(this.path);
  final String path;
}

final class StageRemoval extends Step {
  const StageRemoval(this.path);
  final String path;
}

final class Commit extends Step {
  const Commit(this.message);
  final String message;
}

/// The status the backend must report at this point, sorted by path.
final class Expect extends Step {
  const Expect(this.lines);
  final List<StatusLine> lines;
}

/// [path]'s blob in HEAD must be exactly [bytes], and the staged blob
/// exactly [staged] (the same bytes unless given).
final class ExpectBlob extends Step {
  ExpectBlob(this.path, List<int> bytes, {List<int>? staged})
    : bytes = Uint8List.fromList(bytes),
      staged = Uint8List.fromList(staged ?? bytes);
  final String path;
  final Uint8List bytes;
  final Uint8List staged;
}

/// [path] must be absent from HEAD's tree.
final class ExpectNotInHead extends Step {
  const ExpectNotInHead(this.path);
  final String path;
}

final class Scenario {
  const Scenario(this.name, this.steps, {this.when = _always});

  final String name;
  final List<Step> steps;

  /// Whether the scenario applies on a file system that ignores letter case
  /// (true on Windows, false in Android app storage).
  final bool Function(bool caseInsensitive) when;

  static bool _always(bool _) => true;
}

/// The working-tree side of the steps; the Git side is the backend's.
void applyToWorkTree(String root, Step step) {
  String at(String path) => p.joinAll(<String>[root, ...path.split('/')]);
  switch (step) {
    case Write(:final String path, :final Uint8List bytes):
      final File file = File(at(path));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes, flush: true);
    case Delete(:final String path):
      File(at(path)).deleteSync();
    case Rename(:final String from, :final String to):
      final File target = File(at(to));
      target.parent.createSync(recursive: true);
      File(at(from)).renameSync(target.path);
    default:
      break;
  }
}

const List<int> _bom = <int>[0xEF, 0xBB, 0xBF];
List<int> _crlf(String text) => utf8.encode(text.replaceAll('\n', '\r\n'));

/// Long enough, and identical before and after, so rename detection (which
/// compares content) has something to work with.
const String _body =
    '# Title\n\nA paragraph that is long enough for rename detection.\n'
    'Another line so the similarity score is meaningful.\n';

List<Scenario> scenarios() => <Scenario>[
  Scenario('empty repository is clean', <Step>[const Expect(<StatusLine>[])]),
  Scenario('untracked files at the root and in nested folders', <Step>[
    Write.text('base.md', _body),
    const Stage('base.md'),
    const Commit('base'),
    Write.text('root.md', 'r\n'),
    Write.text('Folder/inner.md', 'i\n'),
    Write.text('Folder/Deeper/deepest.md', 'd\n'),
    const Expect(<StatusLine>[
      '?? Folder/Deeper/deepest.md',
      '?? Folder/inner.md',
      '?? root.md',
    ]),
  ]),
  Scenario('untracked files before the first commit', <Step>[
    Write.text('first.md', 'f\n'),
    Write.text('Folder/second.md', 's\n'),
    const Expect(<StatusLine>['?? Folder/second.md', '?? first.md']),
  ]),
  Scenario('committed tree is clean', <Step>[
    Write.text('a.md', 'a\n'),
    Write.text('Folder/b.md', 'b\n'),
    const Stage('a.md'),
    const Stage('Folder/b.md'),
    const Commit('two notes'),
    const Expect(<StatusLine>[]),
  ]),
  Scenario('modified, deleted, and renamed in the working tree only', <Step>[
    Write.text('modified.md', 'one\n'),
    Write.text('deleted.md', 'gone soon\n'),
    Write.text('renamed.md', _body),
    const Stage('modified.md'),
    const Stage('deleted.md'),
    const Stage('renamed.md'),
    const Commit('three notes'),
    Write.text('modified.md', 'one\ntwo\n'),
    const Delete('deleted.md'),
    const Rename('renamed.md', 'Moved/renamed.md'),
    // An unstaged rename is a deletion plus an untracked file, as in Git.
    const Expect(<StatusLine>[
      '?? Moved/renamed.md',
      ' D deleted.md',
      ' M modified.md',
      ' D renamed.md',
    ]),
  ]),
  Scenario('staged addition, modification, deletion, and rename', <Step>[
    Write.text('modified.md', 'one\n'),
    Write.text('deleted.md', 'gone soon\n'),
    Write.text('renamed.md', _body),
    const Stage('modified.md'),
    const Stage('deleted.md'),
    const Stage('renamed.md'),
    const Commit('three notes'),
    Write.text('modified.md', 'one\ntwo\n'),
    const Stage('modified.md'),
    const Delete('deleted.md'),
    const StageRemoval('deleted.md'),
    const Rename('renamed.md', 'Moved/renamed.md'),
    const StageRemoval('renamed.md'),
    const Stage('Moved/renamed.md'),
    Write.text('added.md', 'new\n'),
    const Stage('added.md'),
    const Expect(<StatusLine>[
      'R  renamed.md -> Moved/renamed.md',
      'A  added.md',
      'D  deleted.md',
      'M  modified.md',
    ]),
  ]),
  Scenario('staged and unstaged changes to the same file', <Step>[
    Write.text('note.md', 'one\n'),
    const Stage('note.md'),
    const Commit('one'),
    Write.text('note.md', 'one\ntwo\n'),
    const Stage('note.md'),
    Write.text('note.md', 'one\ntwo\nthree\n'),
    Write.text('fresh.md', 'a\n'),
    const Stage('fresh.md'),
    Write.text('fresh.md', 'a\nb\n'),
    const Expect(<StatusLine>['AM fresh.md', 'MM note.md']),
    ExpectBlob(
      'note.md',
      utf8.encode('one\n'),
      staged: utf8.encode('one\ntwo\n'),
    ),
  ]),
  Scenario('ignored files are not untracked', <Step>[
    Write.text('.gitignore', '*.tmp\n'),
    const Stage('.gitignore'),
    const Commit('ignore'),
    Write.text('scratch.tmp', 't\n'),
    Write.text('Folder/Deeper/cache.tmp', 't\n'),
    Write.text('keep.md', 'k\n'),
    const Expect(<StatusLine>[
      '!! Folder/Deeper/cache.tmp',
      '?? keep.md',
      '!! scratch.tmp',
    ]),
  ]),
  Scenario('Unicode paths', <Step>[
    Write.text('Заметки/Идея.md', 'идея\n'),
    Write.text('日本語.md', 'ノート\n'),
    const Stage('Заметки/Идея.md'),
    const Stage('日本語.md'),
    const Commit('unicode'),
    const Expect(<StatusLine>[]),
    Write.text('Заметки/Идея.md', 'идея\nещё\n'),
    // NFC "é" (U+00E9), as Plumo writes names.
    Write.text('café.md', 'c\n'),
    Write.text('emoji \u{1F642}.md', 'e\n'),
    const Expect(<StatusLine>[
      '?? café.md',
      '?? emoji \u{1F642}.md',
      ' M Заметки/Идея.md',
    ]),
    ExpectBlob('Заметки/Идея.md', utf8.encode('идея\n')),
  ]),
  Scenario('case-only rename on a case-insensitive file system', <Step>[
    Write.text('Note.md', _body),
    const Stage('Note.md'),
    const Commit('note'),
    const Rename('Note.md', 'note.md'),
    // With core.ignorecase, Git matches note.md to the index entry
    // Note.md, so a case-only rename is invisible until it is staged.
    const Expect(<StatusLine>[]),
    const StageRemoval('Note.md'),
    const Stage('note.md'),
    const Expect(<StatusLine>['R  Note.md -> note.md']),
    const Commit('rename'),
    const Expect(<StatusLine>[]),
    ExpectBlob('note.md', utf8.encode(_body)),
    const ExpectNotInHead('Note.md'),
  ], when: _caseInsensitiveOnly),
  Scenario('case-only rename on a case-sensitive file system', <Step>[
    Write.text('Note.md', _body),
    const Stage('Note.md'),
    const Commit('note'),
    const Rename('Note.md', 'note.md'),
    const Expect(<StatusLine>[' D Note.md', '?? note.md']),
    const StageRemoval('Note.md'),
    const Stage('note.md'),
    const Expect(<StatusLine>['R  Note.md -> note.md']),
    const Commit('rename'),
    const Expect(<StatusLine>[]),
    const ExpectNotInHead('Note.md'),
  ], when: _caseSensitiveOnly),
  Scenario('bytes are preserved exactly', <Step>[
    Write('bom-crlf.md', <int>[..._bom, ..._crlf('# Title\nline\n')]),
    Write('lf.md', utf8.encode('# Title\nline\n')),
    Write('mixed.md', utf8.encode('a\r\nb\nc\rd\r\n')),
    Write('no-final-newline.md', utf8.encode('last line')),
    Write('cyrillic-crlf.md', _crlf('Привет\nмир\n')),
    Write('all-bytes.bin', <int>[for (int i = 0; i < 256; i++) i]),
    const Stage('bom-crlf.md'),
    const Stage('lf.md'),
    const Stage('mixed.md'),
    const Stage('no-final-newline.md'),
    const Stage('cyrillic-crlf.md'),
    const Stage('all-bytes.bin'),
    const Commit('bytes'),
    // No phantom changes: nothing converts line endings.
    const Expect(<StatusLine>[]),
    ExpectBlob('bom-crlf.md', <int>[..._bom, ..._crlf('# Title\nline\n')]),
    ExpectBlob('lf.md', utf8.encode('# Title\nline\n')),
    ExpectBlob('mixed.md', utf8.encode('a\r\nb\nc\rd\r\n')),
    ExpectBlob('no-final-newline.md', utf8.encode('last line')),
    ExpectBlob('cyrillic-crlf.md', _crlf('Привет\nмир\n')),
    ExpectBlob('all-bytes.bin', <int>[for (int i = 0; i < 256; i++) i]),
  ]),
  Scenario('status through add, commit, and later changes', <Step>[
    Write.text('life.md', 'v1\n'),
    const Expect(<StatusLine>['?? life.md']),
    const Stage('life.md'),
    const Expect(<StatusLine>['A  life.md']),
    const Commit('v1'),
    const Expect(<StatusLine>[]),
    Write.text('life.md', 'v1\nv2\n'),
    const Expect(<StatusLine>[' M life.md']),
    const Stage('life.md'),
    const Expect(<StatusLine>['M  life.md']),
    const Commit('v2'),
    const Expect(<StatusLine>[]),
    ExpectBlob('life.md', utf8.encode('v1\nv2\n')),
    const Delete('life.md'),
    const Expect(<StatusLine>[' D life.md']),
    const StageRemoval('life.md'),
    const Expect(<StatusLine>['D  life.md']),
    const Commit('gone'),
    const Expect(<StatusLine>[]),
    const ExpectNotInHead('life.md'),
  ]),
  Scenario('same-size edit right after a commit', <Step>[
    // Autosave can rewrite a note within the same second and to the same
    // length; a status that trusts file size and time alone misses it.
    Write.text('racy.md', 'aaaa\n'),
    const Stage('racy.md'),
    const Commit('racy'),
    Write.text('racy.md', 'bbbb\n'),
    const Expect(<StatusLine>[' M racy.md']),
  ]),
];

bool _caseInsensitiveOnly(bool caseInsensitive) => caseInsensitive;
bool _caseSensitiveOnly(bool caseInsensitive) => !caseInsensitive;

/// Whether the file system under [dir] ignores letter case.
bool fileSystemIgnoresCase(Directory dir) {
  final File probe = File(p.join(dir.path, 'CaseProbe.tmp'));
  probe.writeAsStringSync('x');
  try {
    return File(p.join(dir.path, 'caseprobe.tmp')).existsSync();
  } finally {
    probe.deleteSync();
  }
}
