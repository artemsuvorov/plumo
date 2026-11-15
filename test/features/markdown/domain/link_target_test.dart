import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/domain/link_target.dart';

void main() {
  group('classifyLink', () {
    test('web and email links may be opened', () {
      for (final String destination in <String>[
        'https://example.com',
        'http://example.com/a%20b?q=1#frag',
        'HTTPS://Example.com/Path',
        '  https://example.com  ',
        'https://пример.рф/страница',
        'mailto:someone@example.com',
        'mailto:someone@example.com?subject=Hi',
      ]) {
        final LinkTarget target = classifyLink(destination);
        expect(target, isA<ExternalLink>(), reason: destination);
        expect(
          allowedLinkSchemes,
          contains((target as ExternalLink).uri.scheme),
          reason: destination,
        );
      }
      expect(
        (classifyLink('https://example.com/a?b=c') as ExternalLink).uri,
        Uri.parse('https://example.com/a?b=c'),
      );
    });

    test('every other scheme is refused', () {
      for (final String destination in <String>[
        'javascript:alert(1)',
        'JavaScript:alert(1)',
        ' javascript:alert(1)',
        'file:///C:/Windows/win.ini',
        'file://server/share/x',
        'data:text/html,<script>alert(1)</script>',
        'vbscript:msgbox(1)',
        'intent://example#Intent;scheme=http;end',
        'content://com.android.contacts/contacts',
        'tel:+123456',
        'sms:+123456',
        'ftp://example.com/file',
        'ms-settings:privacy',
        'shell:startup',
        r'C:\Windows\System32\cmd.exe',
        'about:blank',
      ]) {
        final LinkTarget target = classifyLink(destination);
        expect(target, isA<UnsupportedLink>(), reason: destination);
        expect((target as UnsupportedLink).reason, isNotEmpty);
      }
    });

    test('explains a refused scheme by name', () {
      expect(
        (classifyLink('javascript:alert(1)') as UnsupportedLink).reason,
        contains('"javascript:"'),
      );
    });

    test('links without a scheme are not opened yet', () {
      for (final String destination in <String>[
        'Other note.md',
        'Other%20note.md#part',
        '../folder/note.md',
        '#heading',
        '//example.com/protocol-relative',
        'example.com',
        '/absolute/path',
      ]) {
        expect(
          classifyLink(destination),
          isA<UnsupportedLink>(),
          reason: destination,
        );
      }
    });

    test('empty and incomplete addresses are refused', () {
      for (final String destination in <String>[
        '',
        '   ',
        'https://',
        'http:',
        'mailto:',
        'https:///path-without-host',
        'http://[bad',
      ]) {
        expect(
          classifyLink(destination),
          isA<UnsupportedLink>(),
          reason: destination,
        );
      }
    });
  });
}
