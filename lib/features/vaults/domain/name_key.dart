/// The match key of a name (ADR-011, section 1a).
///
/// Wherever two names or paths are compared as "the same name" (link
/// resolution, title lookup, collision checks), both sides go through this
/// one function, so the answer is the same on every platform and never
/// depends on whether a filesystem ignores case. Identity still uses the
/// name exactly as stored.
///
/// Locale-independent lower case. Unicode NFC belongs here too and waits
/// for an approved normalization dependency; until then, names that differ
/// only in normalization form do not match.
String nameKey(String name) => name.toLowerCase();
