# Plumo's libgit2 for Windows

`libgit2.dll` here replaces the one git2dart_binaries 1.14.1 bundles, in
Plumo's Windows app (`windows/CMakeLists.txt`) and in `flutter test` on
Windows (`test/flutter_test_config.dart`). It is libgit2 1.9.7, the same
release, with one patch (M6 slice 2, owner's decision of 2026-11-28).

## Why

On Windows, libgit2 uses WinHTTP for HTTP and HTTPS. Upstream 1.9.7 sets
WinHTTP's name-resolution, send, and receive timeouts to infinite and its
connect timeout to 60 s, and ignores `GIT_OPT_SET_SERVER_CONNECT_TIMEOUT`
and `GIT_OPT_SET_SERVER_TIMEOUT`, which reach only libgit2's own socket
stream (used on Android and Linux). Measured with both options at 3 s,
before the patch:

| Case | Unpatched |
|---|---|
| Unreachable address | 21 s (Windows' TCP retry limit) |
| Server accepts, never answers (HTTP) | still blocked after 6 min |
| Stalled TLS handshake | still blocked after about 13 min |

A blocked native call cannot be interrupted, so a stalled server blocked
sync without bound.

## The patch

`winhttp-timeouts.patch` changes only `src/libgit2/transports/winhttp.c`.
Both `WinHttpSetTimeouts` calls (session and request) now take:

- name resolution and connect: the connect timeout option;
- send and receive: the server timeout option;
- when an option is unset (zero): 60 s, so that no timeout is infinite.

Plumo sets both options once per process (`TransportTimeouts.fixed` in
`lib/features/sync/data/git/libgit2_direct.dart`).

## Building

```powershell
powershell -File native\libgit2-windows\build.ps1
```

The script downloads the two source archives if they are missing, checks
their SHA-256, applies the patch, and builds with Ninja and MSVC x64 the way
git2dart_binaries builds its own DLL: Release, `-DUSE_SSH=libssh2`,
`-DEXPERIMENTAL_SHA256=ON`, upstream defaults otherwise (HTTPS through
WinHTTP, static C runtime). It does not build libssh2 or OpenSSL: the DLL
links to the `libssh2.dll` that git2dart_binaries ships, through an import
library generated from that DLL's exports. It writes `libgit2.dll` and
`libgit2.dll.sha256` here.

| Input | Pinned |
|---|---|
| libgit2 | v1.9.7, `libgit2-1.9.7.tar.gz`, SHA-256 `1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7` |
| libssh2 headers | 1.11.1, `libssh2-1.11.1.tar.gz`, SHA-256 `82b35c61c78b475647bdc981a183c5b5ab0d979e1caee94186e8f9150f2b0d0d` |
| libssh2.dll | from git2dart_binaries 1.14.1, SHA-256 `86a7b71eec9de39a2daa2fc96167a54c214a3e4489f998f7b7b0f2dbfa928e9b` |
| Toolchain | Visual Studio 2022 17.14, MSVC 14.44.35207, its bundled CMake and Ninja |

`/Brepro` makes the build reproducible: two builds with this toolchain
gave the same bytes. Another MSVC version gives other bytes; record its
hash when rebuilding.

The result has the same imports and the same 950 exports as the DLL
git2dart_binaries ships.

## Checks

- The Windows app build stops if `libgit2.dll` does not match
  `libgit2.dll.sha256`.
- `test/features/sync/data/git/patched_libgit2_test.dart` checks that
  Windows tests load this DLL and that it matches the recorded hash.
- The transport tests (`test/features/sync/data/git/git_transport_test.dart`
  and `integration_test_network/git_transport_test.dart`) measure every
  stall case on Windows; the results are in `docs/09-milestones.md`, M6.

## Upgrading

A git2dart_binaries or libgit2 upgrade is a change of its own (ADR-014,
section 2): update the pins in `build.ps1`, check that the patch still
applies and is still needed, rebuild, record the new hash, and run the
transport tests on Windows again.
