import 'package:material_ui/material_ui.dart';

import '../domain/link_target.dart';

/// Makes the app's [ExternalLinkOpener] available to the widgets below, so
/// that pages do not depend on a platform plugin.
class ExternalLinks extends InheritedWidget {
  const ExternalLinks({super.key, required this.open, required super.child});

  final ExternalLinkOpener open;

  static ExternalLinkOpener? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ExternalLinks>()?.open;

  @override
  bool updateShouldNotify(ExternalLinks oldWidget) => open != oldWidget.open;
}

/// Follows a link the user activated in a note: opens it if it is on the
/// allow-list, and otherwise says why not. Never throws.
Future<void> followLink(BuildContext context, String destination) async {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  void explain(String message) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  switch (classifyLink(destination)) {
    case UnsupportedLink(:final String reason):
      explain(reason);
    case ExternalLink(:final Uri uri):
      final ExternalLinkOpener? open = ExternalLinks.maybeOf(context);
      final bool opened = open != null && await open(uri);
      if (!opened) {
        explain('The link could not be opened: $uri');
      }
  }
}
