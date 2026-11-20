import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

LinkUpdateJournal _journal({JournalStatus status = JournalStatus.applying}) {
  final Uint8List original = _bytes('See [[Plan]] and [[Plan#Goals|goals]].\n');
  const List<TargetEdit> edits = <TargetEdit>[
    TargetEdit(start: 6, end: 10, oldTarget: 'Plan', newTarget: 'Roadmap'),
    TargetEdit(start: 19, end: 23, oldTarget: 'Plan', newTarget: 'Roadmap'),
  ];
  return LinkUpdateJournal(
    id: '20261120T120000Z-0001',
    vault: 'vault-1',
    created: DateTime.utc(2026, 11, 20, 12),
    description: 'Rename Plan to Roadmap',
    status: status,
    entries: <JournalEntry>[
      JournalEntry(
        path: VaultPath.parse('Notes/A.md'),
        original: original,
        edits: edits,
        updatedHash: hashOf(updatedBytesOf(original, edits)),
      ),
    ],
    excluded: <ExcludedNote>[
      ExcludedNote(VaultPath.parse('B.md'), 'It is not UTF-8 text.'),
    ],
  );
}

void main() {
  group('applyTargetEdits', () {
    const String text = 'a [[Old]] b [[Old|x]]';

    test('replaces only the given ranges', () {
      expect(
        applyTargetEdits(text, const <TargetEdit>[
          TargetEdit(start: 14, end: 17, oldTarget: 'Old', newTarget: 'B/New'),
          TargetEdit(start: 4, end: 7, oldTarget: 'Old', newTarget: 'New'),
        ]),
        'a [[New]] b [[B/New|x]]',
      );
    });

    test('refuses an edit that does not find its old target', () {
      expect(
        () => applyTargetEdits(text, const <TargetEdit>[
          TargetEdit(start: 3, end: 6, oldTarget: 'Old', newTarget: 'New'),
        ]),
        throwsArgumentError,
      );
    });

    test('refuses overlapping or out-of-range edits', () {
      expect(
        () => applyTargetEdits(text, const <TargetEdit>[
          TargetEdit(start: 4, end: 7, oldTarget: 'Old', newTarget: 'N'),
          TargetEdit(start: 5, end: 7, oldTarget: 'ld', newTarget: 'N'),
        ]),
        throwsArgumentError,
      );
      expect(
        () => applyTargetEdits(text, const <TargetEdit>[
          TargetEdit(start: 20, end: 30, oldTarget: 'x', newTarget: 'N'),
        ]),
        throwsArgumentError,
      );
    });

    for (final String bad in <String>[
      '',
      ' New',
      'New ',
      'a]b',
      'a[b',
      'a|b',
      'a#b',
      r'a\b',
      'a\nb',
    ]) {
      test('refuses the new target "${jsonEncode(bad)}"', () {
        expect(linkTargetProblem(bad), isNotNull);
        expect(
          () => applyTargetEdits(text, <TargetEdit>[
            TargetEdit(start: 4, end: 7, oldTarget: 'Old', newTarget: bad),
          ]),
          throwsArgumentError,
        );
      });
    }

    test('accepts folders, .md, and any script', () {
      for (final String good in <String>[
        'A/B/New',
        'New.md',
        '\u0417\u0430\u043C\u0435\u0442\u043A\u0430',
      ]) {
        expect(linkTargetProblem(good), isNull, reason: good);
      }
    });
  });

  group('updatedBytesOf keeps every byte but the targets', () {
    final Map<String, (String, String)> files = <String, (String, String)>{
      'byte-order mark and CRLF': (
        '\uFEFF# T\r\n\r\n[[Old]]  \r\n',
        '\uFEFF# T\r\n\r\n[[New]]  \r\n',
      ),
      'mixed line endings': ('a\r\n[[Old]]\nb\rc', 'a\r\n[[New]]\nb\rc'),
      'trailing whitespace, tabs, no final newline': (
        '\t[[Old]] \t',
        '\t[[New]] \t',
      ),
      'non-ASCII around the link': (
        '\u00E9 [[Old]] \u{1F600}',
        '\u00E9 [[New]] \u{1F600}',
      ),
    };
    files.forEach((String name, (String, String) file) {
      test(name, () {
        final Uint8List original = _bytes(file.$1);
        // Offsets are into the decoded text: without the mark, with LF
        // where the file used only CRLF.
        final String decoded = file.$1
            .replaceFirst('\uFEFF', '')
            .replaceAll(name.contains('CRLF') ? '\r\n' : '\u0000', '\n');
        final int start = decoded.indexOf('Old');
        expect(
          updatedBytesOf(original, <TargetEdit>[
            TargetEdit(
              start: start,
              end: start + 3,
              oldTarget: 'Old',
              newTarget: 'New',
            ),
          ]),
          _bytes(file.$2),
        );
      });
    });
  });

  group('the journal', () {
    test('reads back what it wrote', () {
      final LinkUpdateJournal journal = _journal();
      final LinkUpdateJournal read = LinkUpdateJournal.decode(journal.encode());

      expect(read.id, journal.id);
      expect(read.vault, 'vault-1');
      expect(read.created, journal.created);
      expect(read.description, 'Rename Plan to Roadmap');
      expect(read.status, JournalStatus.applying);
      expect(read.entries.single.path, VaultPath.parse('Notes/A.md'));
      expect(read.entries.single.original, journal.entries.single.original);
      expect(read.entries.single.edits, journal.entries.single.edits);
      expect(
        read.entries.single.updatedHash,
        journal.entries.single.updatedHash,
      );
      expect(read.excluded.single.reason, 'It is not UTF-8 text.');
      expect(read.encode(), journal.encode(), reason: 'stable form');
    });

    test('keeps outcomes', () {
      final LinkUpdateJournal journal = _journal().copyWith(
        status: JournalStatus.applied,
        entries: <JournalEntry>[
          _journal().entries.single.withOutcome(
            NoteOutcome.writeFailed,
            'Disk full',
          ),
        ],
      );
      final JournalEntry read = LinkUpdateJournal.decode(journal.encode())
          .entries
          .single;
      expect(read.outcome, NoteOutcome.writeFailed);
      expect(read.detail, 'Disk full');
    });

    String tamper(String stored, String Function(String body) change) {
      final Map<String, Object?> outer =
          jsonDecode(stored) as Map<String, Object?>;
      outer['body'] = change(outer['body']! as String);
      return jsonEncode(outer);
    }

    final Map<String, String Function(String)> damaged =
        <String, String Function(String)>{
          'truncated': (String s) => s.substring(0, s.length ~/ 2),
          'empty': (String s) => '',
          'not JSON': (String s) => 'garbage',
          'unknown format': (String s) =>
              s.replaceFirst('"format":1', '"format":2'),
          'a changed body': (String s) =>
              tamper(s, (String b) => b.replaceFirst('Roadmap', 'Roadmaq')),
        };
    damaged.forEach((String name, String Function(String) change) {
      test('is unreadable when $name', () {
        expect(
          () => LinkUpdateJournal.decode(change(_journal().encode())),
          throwsA(isA<JournalUnreadable>()),
        );
      });
    });

    test('is unreadable when an original does not match its hash', () {
      // A body that is consistent with its checksum but not with itself.
      final String stored = _journal().encode();
      final Map<String, Object?> outer =
          jsonDecode(stored) as Map<String, Object?>;
      final String body = (outer['body']! as String).replaceFirst(
        base64Encode(_journal().entries.single.original),
        base64Encode(_bytes('something else')),
      );
      outer['body'] = body;
      outer['checksum'] = hashOf(utf8.encode(body));
      expect(
        () => LinkUpdateJournal.decode(jsonEncode(outer)),
        throwsA(isA<JournalUnreadable>()),
      );
    });
  });

  group('a note state comes from its bytes', () {
    final JournalEntry entry = _journal().entries.single;

    test('original, updated, missing, or changed elsewhere', () {
      expect(entry.stateOf(entry.original), NoteState.original);
      expect(entry.stateOf(entry.updated), NoteState.updated);
      expect(entry.stateOf(null), NoteState.missing);
      expect(
        entry.stateOf(_bytes('See [[Plan]] and more.\n')),
        NoteState.changedElsewhere,
      );
    });

    test('the updated bytes come from the original and the edits', () {
      expect(
        utf8.decode(entry.updated!),
        'See [[Roadmap]] and [[Roadmap#Goals|goals]].\n',
      );
    });

    test('a record that does not add up gives no updated bytes', () {
      final JournalEntry wrong = JournalEntry(
        path: entry.path,
        original: entry.original,
        edits: entry.edits,
        updatedHash: hashOf(_bytes('other')),
      );
      expect(wrong.updated, isNull);
    });
  });
}
