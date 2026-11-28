/// Which remotes M6 may reach (owner, 2026-11-29): only a repository on
/// this device, as the local bare remotes of the tests are. A hosted
/// remote needs M7's account setup, and on Windows the patched libgit2
/// validated there (ADR-014, section 8), so M6 never reaches one.
library;

/// Whether [url] names a repository on this device: an absolute path
/// (`/data/...`, `C:\...`) or a `file:` URL. Network shares, and every
/// other scheme (`https:`, `ssh:`, `git:`, `user@host:path`), are not.
bool isRemoteOnThisDevice(String url) {
  if (url.startsWith(r'\\') || url.startsWith('//')) {
    return false; // A network share.
  }
  if (url.startsWith('file:///')) {
    return true;
  }
  if (url.startsWith('/')) {
    return true;
  }
  return RegExp(r'^[A-Za-z]:[\\/]').hasMatch(url);
}
