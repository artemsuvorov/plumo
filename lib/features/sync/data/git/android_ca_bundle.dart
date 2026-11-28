import 'dart:io';

import 'package:git2dart_binaries/git2dart_binaries.dart' as binaries;

/// The CA bundle libgit2 verifies TLS with on Android: the Mozilla bundle
/// shipped in git2dart_binaries, extracted to the app's cache (ADR-014,
/// section 7). Null on every other platform, where libgit2 uses the
/// operating system's TLS and certificate store.
///
/// Each Git worker applies it before its first transfer. Without it,
/// libgit2 on Android trusts no root and refuses every certificate:
/// verification is never off, so that fails closed.
Future<String?> androidCaBundle() async =>
    Platform.isAndroid ? binaries.AndroidSSLHelper.initialize() : null;
