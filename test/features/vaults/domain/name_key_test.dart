import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/domain/heading_anchor.dart';
import 'package:plumo/features/links/domain/link_resolution.dart';
import 'package:plumo/features/markdown/domain/wiki_link.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/name_key.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/vault_fakes.dart';

// Written with escapes, so the composed and decomposed forms are visible.
const String cafeComposed = 'Caf\u00E9'; // é as one character
const String cafeDecomposed = 'Cafe\u0301'; // e + combining acute
const String yotComposed = '\u0419\u043E\u0434'; // Йод
const String yotDecomposed = '\u0418\u0306\u043E\u0434'; // И + breve, од
const String yoComposed = '\u0401\u043B\u043A\u0430'; // Ёлка
const String yoDecomposed = '\u0415\u0308\u043B\u043A\u0430'; // Е + diaeresis

void main() {
  group('the match key (ADR-011, section 1a)', () {
    test('composed and decomposed forms are the same name', () {
      expect(sameName(cafeComposed, cafeDecomposed), isTrue);
      expect(sameName(yotComposed, yotDecomposed), isTrue);
      expect(sameName(yoComposed, yoDecomposed), isTrue);
    });

    test('letter case is ignored, in any script and form', () {
      expect(sameName('Idea.md', 'idea.MD'), isTrue);
      expect(sameName(cafeComposed, 'CAFE\u0301'), isTrue);
      expect(sameName(yotDecomposed, '\u0439\u043E\u0434'), isTrue); // йод
      expect(
        sameName(
          '\u0421\u041F\u0418\u0421\u041E\u041A',
          '\u0441\u043F\u0438\u0441\u043E\u043A',
        ),
        isTrue,
      );
    });

    test('distinct Cyrillic letters stay distinct', () {
      // ё and е, й and и are different letters, not accented forms.
      expect(sameName(yoComposed, '\u0415\u043B\u043A\u0430'), isFalse);
      expect(sameName(yotComposed, '\u0418\u043E\u0434'), isFalse);
    });

    test('compatibility characters are not collapsed (NFC, not NFKC)', () {
      expect(sameName('\uFB01le', 'file'), isFalse); // ﬁ ligature
      expect(sameName('x\u00B2', 'x2'), isFalse); // superscript two
      expect(sameName('\uFF21', 'A'), isFalse); // full-width A
      expect(sameName('a\u00A0b', 'a b'), isFalse); // no-break space
      expect(sameName('\u2460', '1'), isFalse); // circled one
    });

    test('canonical singletons are the same name, as NFC defines', () {
      // The Kelvin and Ohm signs are canonically K and Omega.
      expect(sameName('\u212A', 'k'), isTrue);
      expect(sameName('\u2126', '\u03C9'), isTrue);
    });

    test('different names stay different', () {
      expect(sameName('Idea.md', 'Idea 2.md'), isFalse);
      expect(sameName(cafeComposed, 'Cafe'), isFalse);
    });
  });

  group('links resolve through the key and keep user data as written', () {
    test('a link in one form finds a file named in the other', () {
      final VaultPath stored = VaultPath.parse('Notes/$cafeDecomposed.md');
      final LinkResolution r = NoteLinkResolver(<VaultPath>[stored])
          .resolve(cafeComposed.toUpperCase(), from: VaultPath.parse('a.md'));
      final VaultPath found = (r as ResolvedLink).note;
      // The stored path comes back exactly, code unit for code unit.
      expect(found.toString().codeUnits, stored.toString().codeUnits);
    });

    test('a path-qualified link in another form resolves too', () {
      final VaultPath stored = VaultPath.parse('$yoDecomposed/$yotComposed.md');
      final LinkResolution r = NoteLinkResolver(<VaultPath>[stored]).resolve(
        '${yoComposed.toLowerCase()}/$yotDecomposed',
        from: VaultPath.parse('a.md'),
      );
      expect(
        (r as ResolvedLink).note.toString().codeUnits,
        stored.toString().codeUnits,
      );
    });

    test('two files that differ only in form are ambiguous', () {
      final LinkResolution r = NoteLinkResolver(<VaultPath>[
        VaultPath.parse('$cafeComposed.md'),
        VaultPath.parse('$cafeDecomposed.md'),
      ]).resolve(cafeComposed, from: VaultPath.parse('a.md'));
      expect((r as AmbiguousLink).candidates, hasLength(2));
    });

    test('a compatibility character does not resolve to its look-alike', () {
      final LinkResolution r = NoteLinkResolver(<VaultPath>[
        VaultPath.parse('file.md'),
      ]).resolve('\uFB01le', from: VaultPath.parse('a.md'));
      expect(r, isA<UnresolvedLink>());
    });

    test('a target to create keeps the form the link was written in', () {
      final LinkResolution r = NoteLinkResolver(const <VaultPath>[])
          .resolve(cafeDecomposed, from: VaultPath.parse('Notes/a.md'));
      expect(
        (r as UnresolvedLink).createAt.toString().codeUnits,
        'Notes/$cafeDecomposed.md'.codeUnits,
      );
    });

    test('a parsed link keeps its text as written', () {
      final WikiLinkParts parts = parseWikiLinkInner(
        '$cafeDecomposed#$yoDecomposed|$yotDecomposed',
      )!;
      expect(parts.target.codeUnits, cafeDecomposed.codeUnits);
      expect(parts.heading!.codeUnits, yoDecomposed.codeUnits);
      expect(parts.label!.codeUnits, yotDecomposed.codeUnits);
    });

    test('heading anchors match across forms and keep accented letters', () {
      final List<NoteHeading> headings = <NoteHeading>[
        const NoteHeading(1, 'Top'),
        const NoteHeading(2, yoDecomposed),
        // x with a tilde has no single-character form; the mark stays.
        const NoteHeading(2, 'x\u0303 y'),
      ];
      expect(resolveHeadingAnchor(headings, yoComposed.toLowerCase()), 1);
      expect(resolveHeadingAnchor(headings, 'X\u0303-Y'), 2);
      expect(resolveHeadingAnchor(headings, 'x y'), isNull);
    });
  });

  group('on the real filesystem', () {
    late Directory root;
    late NoteService notes;

    setUp(() {
      root = Directory.systemTemp.createTempSync('name_key');
      notes = NoteService(SerializedVaultStorage(LocalVaultStorage(root.path)));
    });

    tearDown(() => root.deleteSync(recursive: true));

    List<String> names() => <String>[
      for (final FileSystemEntity e in root.listSync()) p.basename(e.path),
    ];

    test(
      'another form of an existing name is refused; names stay as typed',
      () async {
        await notes.createNote(VaultPath.root, cafeDecomposed);
        await expectLater(
          notes.createNote(VaultPath.root, cafeComposed.toUpperCase()),
          throwsA(isA<NoteActionRejected>()),
        );
        expect(names(), hasLength(1));
        expect(names().single.codeUnits, '$cafeDecomposed.md'.codeUnits);
      },
    );

    test(
      'a rename to another form of the same name is stored as typed',
      () async {
        final VaultPath before = await notes.createNote(
          VaultPath.root,
          yotDecomposed,
        );
        await notes.rename(before, yotComposed);
        expect(names().single.codeUnits, '$yotComposed.md'.codeUnits);
      },
    );
  });

  group('names in a folder collide through the key', () {
    Uint8List text(String s) => Uint8List.fromList(utf8.encode(s));

    test('a name in another form of an existing one is refused', () async {
      final FakeVaultStorage disk = FakeVaultStorage();
      disk.files[VaultPath.parse('$cafeDecomposed.md')] = text('x');
      final NoteService notes = NoteService(SerializedVaultStorage(disk));

      await expectLater(
        notes.createNote(VaultPath.root, cafeComposed),
        throwsA(isA<NoteActionRejected>()),
      );
      expect(disk.files.keys, hasLength(1));
    });

    test('names are stored exactly as typed', () async {
      final FakeVaultStorage disk = FakeVaultStorage();
      final NoteService notes = NoteService(SerializedVaultStorage(disk));

      final VaultPath created = await notes.createNote(
        VaultPath.root,
        yotDecomposed,
      );

      expect(created.name.codeUnits, '$yotDecomposed.md'.codeUnits);
      expect(
        disk.files.keys.single.toString().codeUnits,
        '$yotDecomposed.md'.codeUnits,
      );
    });

    test(
      'renaming a note to another form of its own name is allowed',
      () async {
        final FakeVaultStorage disk = FakeVaultStorage();
        final VaultPath before = VaultPath.parse('$cafeDecomposed.md');
        disk.files[before] = text('body');
        final NoteService notes = NoteService(SerializedVaultStorage(disk));

        final VaultPath after = await notes.rename(before, cafeComposed);

        expect(after.name.codeUnits, '$cafeComposed.md'.codeUnits);
        expect(disk.files.keys.single, after);
        expect(utf8.decode(disk.files[after]!), 'body', reason: 'content kept');
      },
    );
  });
}
