import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/commands/presentation/command.dart';

Command _command(
  String label, {
  List<SingleActivator> shortcuts = const <SingleActivator>[],
  bool enabled = true,
  bool inPalette = true,
  void Function()? run,
}) => Command(
  id: label,
  label: label,
  shortcuts: shortcuts,
  enabled: enabled,
  inPalette: inPalette,
  run: run ?? () {},
);

void main() {
  group('shortcutLabel', () {
    test('names modifiers in a fixed order', () {
      expect(
        shortcutLabel(
          const SingleActivator(
            LogicalKeyboardKey.keyN,
            control: true,
            shift: true,
          ),
        ),
        'Ctrl+Shift+N',
      );
      expect(
        shortcutLabel(
          const SingleActivator(
            LogicalKeyboardKey.backslash,
            control: true,
            shift: true,
          ),
        ),
        r'Ctrl+Shift+\',
      );
    });

    test('names keys without a printable character', () {
      expect(shortcutLabel(const SingleActivator(LogicalKeyboardKey.f2)), 'F2');
      expect(
        shortcutLabel(
          const SingleActivator(LogicalKeyboardKey.pageDown, control: true),
        ),
        'Ctrl+PgDn',
      );
      expect(
        shortcutLabel(
          const SingleActivator(LogicalKeyboardKey.tab, control: true),
        ),
        'Ctrl+Tab',
      );
      expect(
        shortcutLabel(const SingleActivator(LogicalKeyboardKey.escape)),
        'Esc',
      );
    });
  });

  group('shortcutBindings', () {
    test('binds every shortcut; a key runs the command only while it is '
        'enabled', () {
      int next = 0;
      int closed = 0;
      bool canClose = false;
      List<Command> commands() => <Command>[
        _command(
          'Next tab',
          shortcuts: const <SingleActivator>[
            SingleActivator(LogicalKeyboardKey.tab, control: true),
            SingleActivator(LogicalKeyboardKey.pageDown, control: true),
          ],
          run: () => next++,
        ),
        _command(
          'Close tab',
          enabled: canClose,
          shortcuts: const <SingleActivator>[
            SingleActivator(LogicalKeyboardKey.keyW, control: true),
          ],
          run: () => closed++,
        ),
      ];
      final Map<ShortcutActivator, VoidCallback> bindings = shortcutBindings(
        commands,
      );
      expect(bindings, hasLength(3));
      VoidCallback keys(LogicalKeyboardKey key) => bindings.entries
          .firstWhere(
            (MapEntry<ShortcutActivator, VoidCallback> e) =>
                (e.key as SingleActivator).trigger == key,
          )
          .value;

      keys(LogicalKeyboardKey.pageDown)();
      keys(LogicalKeyboardKey.keyW)();
      expect((next, closed), (1, 0));

      // Enabled after the bindings were made: the key sees it.
      canClose = true;
      keys(LogicalKeyboardKey.keyW)();
      expect(closed, 1);
    });

    test('refuses two commands on the same keys', () {
      expect(
        () => shortcutBindings(
          () => <Command>[
            _command(
              'A',
              shortcuts: const <SingleActivator>[
                SingleActivator(LogicalKeyboardKey.keyA, control: true),
              ],
            ),
            _command(
              'B',
              shortcuts: const <SingleActivator>[
                SingleActivator(LogicalKeyboardKey.keyA, control: true),
              ],
            ),
          ],
        ),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('matchCommands', () {
    final List<Command> commands = <Command>[
      _command('New note'),
      _command('New folder'),
      _command('Split right'),
      _command('Split down'),
      _command('Toggle sidebar'),
      _command('Rename note'),
      _command('Close tab', enabled: false),
      _command('Previous tab', inPalette: false),
    ];

    List<String> labels(String query) => <String>[
      for (final Command c in matchCommands(commands, query)) c.label,
    ];

    test('an empty query offers every enabled palette command in order', () {
      expect(labels(''), <String>[
        'New note',
        'New folder',
        'Split right',
        'Split down',
        'Toggle sidebar',
        'Rename note',
      ]);
    });

    test('every query word must match; word starts rank first', () {
      expect(labels('new f'), <String>['New folder']);
      expect(labels('note'), <String>['New note', 'Rename note']);
      expect(labels('SPLIT'), <String>['Split right', 'Split down']);
      expect(labels('bar'), <String>['Toggle sidebar']);
      expect(labels('ote'), <String>['New note', 'Rename note']);
      // Word starts first, then labels that only contain the letters.
      expect(labels('n'), <String>[
        'New note',
        'New folder',
        'Rename note',
        'Split down',
      ]);
    });

    test('leaves out disabled and key-only commands', () {
      expect(labels('tab'), isEmpty);
    });
  });
}
