import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// The match key of a name (ADR-011, section 1a).
///
/// Wherever two names or paths are compared as "the same name" (link
/// resolution, title lookup, sibling collisions, heading anchors, and the
/// index), both sides go through this one function, so the answer is the
/// same on every platform and never depends on whether a filesystem
/// ignores case or normalizes Unicode.
///
/// The key is for comparing only. File names, stored paths, and note text
/// are never replaced by it.
///
/// Unicode NFC (canonical composition) and locale-independent lower case:
/// `é` typed as one character and as `e` plus a combining accent are the
/// same name, and so are `Й` and `й`. Compatibility normalization (NFKC) is
/// deliberately not applied, so distinct characters such as `ﬁ` and `fi`,
/// `²` and `2`, or full-width `Ａ` and `A` stay different names.
String nameKey(String name) => unorm.nfc(name.toLowerCase());

/// Whether [a] and [b] are the same name for the app: equal [nameKey]s.
bool sameName(String a, String b) => a == b || nameKey(a) == nameKey(b);
