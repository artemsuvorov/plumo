/// Representative Markdown for the spike. Synthetic; LF line endings.
const String fixture = '''
# Roadmap

Notes stay **ordinary Markdown files**. Sync is _built in_, and ~~never~~ the
app works offline. See [Sync design](Sync%20design.md) and <https://example.com>.

## Next up #planning

- [x] Local vault and note lifecycle
- [ ] Markdown experience
  - nested item with `inline code`
  - a wiki link: [[Editor modes]] and [[Sync design|the sync notes]]
1. first
2. second

> Rendering never rewrites the file.

```dart
final x = '[[not a link]]';
```

Inline `[[also not a link]]` here.

| Mode | Editable |
|:-----|---------:|
| Source | yes |
| Reading | no |

---

![diagram](assets/diagram.png)

<div>raw html</div>

Unicode: Заметка 日本語 ✓ and a [bad link](javascript:alert(1)).
''';

/// Variants of one small note that differ only in on-disk representation, as
/// the editor would see them after `decodeNote` (see the app's note codec).
const Map<String, String> formatVariants = <String, String>{
  'lf': '# Title\n\nSome **bold** text\n- item\n',
  'no trailing newline': '# Title\n\nSome **bold** text',
  'crlf kept': '# Title\r\n\r\nSome **bold** text\r\n',
  'mixed': '# Title\r\n\nSome **bold** text\rlast',
  'trailing spaces': '# Title  \n\n\n\ntext   \n\n\n',
  'tabs': '-\titem\n\t- nested\n',
  'unicode': 'Заметка 日本語 ✓ 👍🏽 é\n',
};

/// About [lines] lines of mixed Markdown for timing.
String largeNote(int lines) {
  final StringBuffer out = StringBuffer();
  for (int i = 0; out.length < lines * 40 && i < lines; i++) {
    switch (i % 8) {
      case 0:
        out.writeln('## Section $i');
      case 1:
        out.writeln();
      case 2:
        out.writeln('Paragraph $i with **bold**, _emphasis_ and `code`.');
      case 3:
        out.writeln('- [ ] task $i with [[Note $i]] and [a link](n$i.md)');
      case 4:
        out.writeln('- item $i');
      case 5:
        out.writeln();
      case 6:
        out.writeln('> quote $i');
      case 7:
        out.writeln();
    }
  }
  return out.toString();
}
