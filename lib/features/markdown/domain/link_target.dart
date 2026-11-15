/// What following a link in a note means.
///
/// A link destination is whatever the note's author, or the author of a
/// pasted or synced note, wrote. Only an explicit allow-list of schemes is
/// ever handed to the platform; everything else is explained instead of
/// opened.
sealed class LinkTarget {
  const LinkTarget();
}

/// A link the platform's browser or mail app may open.
final class ExternalLink extends LinkTarget {
  const ExternalLink(this.uri);

  final Uri uri;
}

/// A link the app does not open, with the reason to show the user.
final class UnsupportedLink extends LinkTarget {
  const UnsupportedLink(this.reason);

  final String reason;
}

/// Opens [uri] outside the app. Returns false when nothing could open it.
///
/// Callers must only pass the [ExternalLink.uri] of a classified link.
typedef ExternalLinkOpener = Future<bool> Function(Uri uri);

/// The schemes that may leave the app.
const Set<String> allowedLinkSchemes = <String>{'http', 'https', 'mailto'};

/// Decides what a link [destination], exactly as written in a note, is.
LinkTarget classifyLink(String destination) {
  final String trimmed = destination.trim();
  if (trimmed.isEmpty) {
    return const UnsupportedLink('This link has no target.');
  }
  final Uri? uri = Uri.tryParse(trimmed);
  if (uri == null) {
    return const UnsupportedLink('This link is not a valid address.');
  }
  if (!uri.hasScheme) {
    // Relative paths, anchors, and "//host" addresses. Links between notes
    // arrive with wiki links in M4.
    return const UnsupportedLink(
      'Links to other notes and files are not supported yet.',
    );
  }
  final String scheme = uri.scheme.toLowerCase();
  if (!allowedLinkSchemes.contains(scheme)) {
    return UnsupportedLink(
      'For safety, "$scheme:" links are not opened. '
      'Only web and email links are.',
    );
  }
  final bool complete = scheme == 'mailto'
      ? uri.path.isNotEmpty
      : uri.host.isNotEmpty;
  if (!complete) {
    return const UnsupportedLink('This link is not a valid address.');
  }
  return ExternalLink(uri);
}
