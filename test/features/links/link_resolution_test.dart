import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/links/domain/heading_anchor.dart';
import 'package:plumo/features/links/domain/link_resolution.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../support/links_vault.dart';

VaultPath path(String p) => VaultPath.parse(p);

void main() {
  group('the links_vault fixture resolves as the manifest says', () {
    late NoteLinkResolver resolver;
    final Map<String, Object?> notes =
        linksVaultManifest()['notes']! as Map<String, Object?>;

    setUpAll(() async {
      // The real catalog, which leaves hidden entries out.
      resolver = NoteLinkResolver(
        await listNotes(LocalVaultStorage(linksVaultPath)),
      );
    });

    for (final MapEntry<String, Object?> note in notes.entries) {
      test(note.key, () {
        final VaultPath from = path(note.key);
        final List<WikiLinkInline> links = wikiLinksOf(
          parseMarkdown(linksVaultNote(note.key)),
        );
        final List<Object?> expected =
            (note.value! as Map<String, Object?>)['links']! as List<Object?>;
        expect(links, hasLength(expected.length));
        for (int i = 0; i < links.length; i++) {
          final Map<String, Object?> want =
              expected[i]! as Map<String, Object?>;
          final String raw = want['raw']! as String;
          final LinkResolution got = resolver.resolve(
            links[i].parts.target,
            from: from,
          );
          switch (want['outcome']) {
            case 'resolved':
              expect(got, isA<ResolvedLink>(), reason: raw);
              final VaultPath target = (got as ResolvedLink).note;
              expect(target, path(want['note']! as String), reason: raw);
              if (want.containsKey('label')) {
                expect(links[i].parts.label, want['label'], reason: raw);
              }
              if (want.containsKey('heading')) {
                final List<NoteHeading> headings = headingsOf(
                  parseMarkdown(linksVaultNote('$target')),
                );
                expect(
                  resolveHeadingAnchor(headings, links[i].parts.heading!),
                  want['heading'],
                  reason: raw,
                );
              }
            case 'ambiguous':
              expect(got, isA<AmbiguousLink>(), reason: raw);
              expect((got as AmbiguousLink).candidates, <VaultPath>[
                for (final Object? c in want['candidates']! as List<Object?>)
                  path(c! as String),
              ], reason: raw);
            case 'unresolved':
              expect(got, isA<UnresolvedLink>(), reason: raw);
              final String? create = want['create'] as String?;
              final UnresolvedLink unresolved = got as UnresolvedLink;
              if (create == null) {
                expect(unresolved.createAt, isNull, reason: raw);
                expect(unresolved.cannotCreate, isNotNull, reason: raw);
              } else {
                expect(unresolved.createAt, path(create), reason: raw);
              }
            case 'invalid':
              expect(got, isA<InvalidLink>(), reason: raw);
          }
        }
        // The fixture's headings, as the manifest lists them.
        expect(
          headingsOf(parseMarkdown(linksVaultNote(note.key)))
              .map((NoteHeading h) => h.text),
          (note.value! as Map<String, Object?>)['headings'],
        );
      });
    }
  });

  group('resolution rules', () {
    final NoteLinkResolver resolver = NoteLinkResolver(<VaultPath>[
      path('Plan.md'),
      path('plan.md'),
      path('Work/Q1/Plan.md'),
      path('Notes/Идеи.md'),
    ]);
    final VaultPath from = path('Notes/Today.md');

    test('entries whose names differ only in case are ambiguous', () {
      final LinkResolution r = resolver.resolve('Plan.md', from: from);
      expect((r as AmbiguousLink).candidates, <VaultPath>[
        path('Plan.md'),
        path('Work/Q1/Plan.md'),
        path('plan.md'),
      ]);
      final LinkResolution exact = resolver.resolve('/PLAN', from: from);
      expect((exact as AmbiguousLink).candidates, hasLength(2));
    });

    test('a path suffix matches at segment boundaries only', () {
      expect(
        (resolver.resolve('q1/plan', from: from) as ResolvedLink).note,
        path('Work/Q1/Plan.md'),
      );
      expect(resolver.resolve('1/Plan', from: from), isA<UnresolvedLink>());
    });

    test('titles match ignoring case in any script', () {
      expect(
        (resolver.resolve('ИДЕИ', from: from) as ResolvedLink).note,
        path('Notes/Идеи.md'),
      );
    });

    test('an empty target is the note itself', () {
      expect((resolver.resolve('', from: from) as ResolvedLink).note, from);
    });

    test('targets that can never name a note are invalid', () {
      for (final String t in <String>['a/../b', './a', 'a//b', r'a\b', 'a/']) {
        expect(resolver.resolve(t, from: from), isA<InvalidLink>(), reason: t);
      }
    });

    test('an unresolved target is created beside the linking note', () {
      expect(
        (resolver.resolve('New idea', from: from) as UnresolvedLink).createAt,
        path('Notes/New idea.md'),
      );
      expect(
        (resolver.resolve(
          'Archive/Old.md',
          from: from,
        ) as UnresolvedLink).createAt,
        path('Archive/Old.md'),
      );
      final UnresolvedLink reserved =
          resolver.resolve('CON', from: from) as UnresolvedLink;
      expect(reserved.createAt, isNull);
      expect(reserved.cannotCreate, isNotNull);
    });
  });

  group('heading anchors', () {
    final List<NoteHeading> headings = headingsOf(
      parseMarkdown(
        '# Top\n\n'
        '## Setup: Step 1!\n\n'
        '## Notes\n\n'
        '## Details\n\n'
        '### Notes\n\n'
        '#### Deep\n\n'
        '## C++ and C#\n\n'
        '## Шаг Ёлки\n',
      ),
    );

    test('case, punctuation, and spacing are ignored', () {
      expect(resolveHeadingAnchor(headings, 'setup   step 1'), 1);
      expect(resolveHeadingAnchor(headings, 'Setup-Step-1'), 1);
      expect(resolveHeadingAnchor(headings, 'c and c'), 6);
      expect(resolveHeadingAnchor(headings, 'шаг ёлки'), 7);
    });

    test('the first duplicate wins; a heading path reaches a later one', () {
      expect(resolveHeadingAnchor(headings, 'Notes'), 2);
      expect(resolveHeadingAnchor(headings, 'Details#Notes'), 4);
      expect(resolveHeadingAnchor(headings, 'Details#Notes#Deep'), 5);
    });

    test('a heading path stays inside the section', () {
      // "Deep" is not inside the first "Notes" section.
      expect(resolveHeadingAnchor(headings, 'Notes#Deep'), isNull);
      expect(resolveHeadingAnchor(headings, 'Setup step 1#Notes'), isNull);
    });

    test('an anchor that is only punctuation matches nothing', () {
      expect(resolveHeadingAnchor(headings, '!!!'), isNull);
      expect(resolveHeadingAnchor(headings, 'Details##Notes'), isNull);
      expect(resolveHeadingAnchor(headings, 'Nowhere'), isNull);
    });
  });
}
