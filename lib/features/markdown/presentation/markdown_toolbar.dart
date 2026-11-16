import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../application/markdown_formatting.dart';

/// The row of formatting buttons above the soft keyboard (touch).
///
/// Tapping a button never takes focus from the text field, so the
/// keyboard stays up and the caret stays where it was. Every button
/// changes only the characters a person would type for the same result.
class MarkdownToolbar extends StatelessWidget {
  const MarkdownToolbar({
    super.key,
    required this.controller,
    required this.undo,
    required this.onEdit,
  });

  final TextEditingController controller;
  final UndoHistoryController undo;

  /// Applies an edit made by a button to the field and the note.
  final ValueChanged<TextEditingValue> onEdit;

  void _apply(TextEditingValue Function(TextEditingValue) edit) =>
      onEdit(edit(controller.value));

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    Widget button(String tooltip, IconData icon, VoidCallback? onPressed) =>
        IconButton(tooltip: tooltip, icon: Icon(icon), onPressed: onPressed);
    return TextFieldTapRegion(
      child: ExcludeFocus(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.chrome,
            border: Border(top: BorderSide(color: colors.border)),
          ),
          child: SizedBox(
            height: density.controlHeight + Space.s,
            child: ValueListenableBuilder<UndoHistoryValue>(
              valueListenable: undo,
              builder: (BuildContext context, UndoHistoryValue history, _) =>
                  ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                    children: <Widget>[
                      button(
                        'Heading',
                        PlumoIcons.heading,
                        () => _apply((v) => toggleLinePrefix(v, '# ')),
                      ),
                      button(
                        'Bold',
                        PlumoIcons.bold,
                        () => _apply((v) => toggleInline(v, '**')),
                      ),
                      button(
                        'Italic',
                        PlumoIcons.italic,
                        () => _apply((v) => toggleInline(v, '*')),
                      ),
                      button(
                        'List',
                        PlumoIcons.bulletList,
                        () => _apply((v) => toggleLinePrefix(v, '- ')),
                      ),
                      button(
                        'Checkbox',
                        PlumoIcons.taskOpen,
                        () => _apply((v) => toggleLinePrefix(v, '- [ ] ')),
                      ),
                      button('Link', PlumoIcons.link, () => _apply(insertLink)),
                      button(
                        'Undo',
                        PlumoIcons.undo,
                        history.canUndo ? undo.undo : null,
                      ),
                      button(
                        'Redo',
                        PlumoIcons.redo,
                        history.canRedo ? undo.redo : null,
                      ),
                    ],
                  ),
            ),
          ),
        ),
      ),
    );
  }
}
