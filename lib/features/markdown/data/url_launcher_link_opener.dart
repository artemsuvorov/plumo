import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// The platform implementation of `ExternalLinkOpener`: hands [uri] to the
/// system's browser or mail app, never to an in-app web view.
Future<bool> openInPlatformApp(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on PlatformException {
    // No app can handle the link, or the platform refused it.
    return false;
  }
}
