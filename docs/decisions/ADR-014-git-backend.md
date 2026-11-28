# ADR-014: Git backend

- Status: **Accepted** (2026-11-22, by the owner), including the decision not to file an upstream issue. Proposed and revised the same day. Implementation is M6's.
- Date: 2026-11-22
- Resolves: D-03 in `docs/12-open-decisions.md`.
- Keeps: ADR-003 (Git first). A backend was found, so it is not reopened.
- Related: ADR-006 (merge engine above the backend), ADR-013 (journal pattern), ADR-015 (layout 2a: bare Git directory, vault attached in memory), ADR-016 (data root), ADR-017 (M7 credentials; kept separate), ADR-018 (conflict copies), and the evidence in `docs/spikes/M5-git-backend.md`, slices 1–8.

## Context

M5 screened every Git implementation that could run in a Flutter app on Windows and Android without a Git executable. Two went on to prototypes:
- **git2dart 0.5.6** (MIT), with **git2dart_binaries 1.14.1**: libgit2 1.9.7 over FFI, with prebuilt libraries per platform and ABI;
- **git_dart 0.4.0** (Apache-2.0): pure Dart.

The rest were rejected in slice 1:
- an own libgit2 binding: kept as the fallback;
- gitoxide: no confirmed push, and a Rust toolchain in both builds;
- libgit2dart: discontinued;
- dart_git: abandoned;
- a wrapped `git` executable: none on Android.

**What Plumo needs from a backend.** Plumo does not need Git's merge or checkout:
- the merge is the app's (ADR-006);
- note contents reach the vault only through Plumo's storage (M5 constraint 4).

So the backend needs only:
- objects, refs, the index, and status;
- tree diffs with rename detection, and blobs, for the merge input (slice 5);
- commits built from Plumo-written bytes (slice 6);
- an atomic compare-and-swap of a ref (slice 7);
- HTTPS fetch and push, with a credential callback and verified TLS (slice 4).

Both candidates ran the same matrices, on the same layout, from the same tests.

## Comparison

| Criterion | git2dart (libgit2) | git_dart |
|---|---|---|
| **Status and local operations** (slice 2, 13 scenarios against real Git) | All pass on Windows and Android. **The status bug** (untracked files omitted) is confirmed as git2dart passing zeroed options; it is worked around by calling libgit2's status directly | Two defects in core behavior: `core.ignorecase` not read (on Windows a case-only rename shows untracked, and staging gives two index entries, a tree that cannot be checked out there); committing the deletion of the last file refused. It cannot list ignored files |
| **Safety defaults** | libgit2 runs no hooks and searches no parent folders when opened by Git directory | **Runs repository hooks by default** (`HookRunner.disk`). `Repository.open` walks up into a parent repository. Negated `.gitignore` folders not re-included. Attached to a missing folder, it reports every note deleted |
| **Layout 2a** (slice 3) | Bare init plus `setWorkdir` in memory (its separate-workdir init writes a `.git` file, so it is not used) | `Repository.at(gitDir, workTree:)`; records no working tree |
| **Merge input** (slice 5, two devices) | Every case, symmetric IDs, rename detection as command-line Git | The same |
| **Commits from Plumo's bytes, no checkout** (slice 6) | Tree equals `git merge-tree` | The same |
| **Crash recovery** (slices 7–8) | 12 simulated points plus 5 real-kill cases pass. A stale anchor must be dropped first ("current tip is not the first parent") | The same. No anchor check |
| **Authentication** (slice 4) | Credentials only when the server asks, from a callback. A made-up token: a controlled error with the token redacted. **A push can "succeed" while the server refused a ref**: the push-update-reference callback must be checked. `Branch.create` once lost libgit2's message (`GIT_ERROR_NONE`) | Sends credentials preemptively, so an anonymous clone with a token was refused. Its HTTP client comes from a global factory shared by every instance |
| **TLS** (slices 4, 8; verification on) | Refuses expired, self-signed, wrong-host, and untrusted-root certificates, on both isolates, in both release builds. **Windows:** the OS's TLS stack (the error text is WinHTTP's). **Android:** OpenSSL with the CA bundle shipped in git2dart_binaries (Mozilla, 2025-11-04, 148 roots), not Android's trust store | Refuses all four the same way. Uses `dart:io` and the platform's trusted roots |
| **Interruption** (slice 4) | Fetch and push cut midway fail cleanly; refs unchanged; retry completes | The same |
| **Performance** (slice 8; Windows release, 2k / 5k notes) | Status 16 / 22 ms; stage the whole vault 6.7 / 16.7 s; first fetch 0.5 / 1.3 s; commit 50 notes 0.4 / 0.7 s | Status 168 / 400 ms; stage everything 22.9 / 73.1 s; first fetch 3.7 / 9.2 s; commit 50 notes 56 / 68 ms |
| **Under ARM64 translation** (2k / 5k) | Status 65 / 48 ms; stage everything 1.8 / 4.4 s; first fetch 1.3 / 3.4 s | Status 290 / 666 ms; stage everything 18 / 110 s; first fetch 19 / 49 s |
| **Memory** (separate debug runs, peak) | 178 / 210 MB | 287 / 342 MB |
| **Isolates and cancellation** (slice 8) | Synchronous FFI: must run on its own isolate, which owns the native handles. A running call cannot be interrupted; fetch and push have abortable progress callbacks (not wired) | Synchronous file I/O, the same worker. Status can be cancelled while it walks tracked files |
| **Release builds** | Windows x64 and the ARM64-only APK under translation pass: native libraries load on the main isolate and in workers | Both pass; there are no native libraries |
| **Size** (uncompressed) | Android arm64: libgit2 1.6 MB, libcrypto 4.0, libssl 0.6, libssh2 0.3 (about 6.5 MB per ABI). Windows: about 8.1 MB of DLLs. The plugin ships four Android ABIs, so packaging must exclude the unused ones (slice 4) | No native code |
| **License** | git2dart and its binaries: MIT. Bundled: libgit2 (GPL-2.0 with the linking exception), OpenSSL 3 (Apache-2.0), libssh2 (BSD-3-Clause). Their notices must ship | Apache-2.0 |
| **Maintenance** (checked 2026-11-22) | A small project: 20 releases since 2023, the last on 2026-09-04, binaries on 2026-11-01. The core, libgit2, is mature and widely used. The status bug has no upstream report of its cause (#25 was closed without one), and none was filed | One author, five releases since 2026-09-16, about 50 downloads a month. Its defects sit in core paths |

## Decision

**Adopt git2dart 0.5.6 with git2dart_binaries 1.14.1 (libgit2 1.9.7) as Plumo's first Git backend**, under the conditions below. git_dart is not adopted for the first release (see "Alternatives").

### 1. Behind Plumo's own ports

- The sync subsystem's domain and application code depend on Plumo's own interfaces, as in the spike:
  - `HistoryReader`: refs, merge base, rename-aware diffs, blobs;
  - `SyncRepository`: stage, reset index paths, an anchored commit, compare-and-swap of a ref, delete a ref;
  - a remote transport: fetch and push with a credential callback.
- Only the Git adapter imports git2dart. No git2dart type crosses the port.
- The spike's git_dart adapters implement the same ports. A later change of backend replaces the adapter, not the sync logic.
- libgit2's merge, checkout, stash, and rebase are not used. Merging is ADR-006's engine; contents reach the vault through Plumo's storage (slice 6).

### 2. Exact versions and a regression gate

- git2dart and git2dart_binaries are pinned to exact versions in `pubspec.yaml`, with no caret ranges.
- **An upgrade is a change of its own:** the slice-2 status matrix, the layout, merge-input, apply, and recovery tests, and the TLS checks run again on both platforms before it lands.
- The spike's tests move into Plumo's test suite with the adapter (M6). The tests that need command-line Git stay host-only. **The spike is a reference, not production code** (owner, 2026-11-28): Plumo's adapter is written for Plumo, and the spike's tests are the checklist of behaviors, rewritten against it.
- **The gate includes Ubuntu CI** (owner, 2026-11-28): libgit2 must load and run in `flutter test` there, shown by a test that ran, not by the Linux binaries being packaged.

### 3. Direct libgit2 calls, kept few and named

The adapter calls these through git2dart_binaries' generated bindings, because git2dart has no correct API for them:
- **status**, with explicit flags: untracked files, untracked folders recursed, ignored files, staged renames detected;
- **`git_reference_create_matching`**, the atomic compare-and-swap of a branch;
- **`git_libgit2_opts`**, only to set the connection and server read/write timeouts (`GIT_OPT_SET_SERVER_CONNECT_TIMEOUT`, `GIT_OPT_SET_SERVER_TIMEOUT`) and read them back. It is variadic, so the generated bindings do not cover it, and git2dart has no setter for these options. **Added by the owner (2026-11-28):** the wrapper exposes only these settings, as fixed, library-global values set once per process, never per repository or per operation.

The first two use `Repository.pointer`, which git2dart marks as internal. **Accepted by the owner (2026-11-22)** on these conditions, which apply to all three:
- they live in one file of the adapter;
- they have their own regression tests;
- the dependencies stay pinned (section 2).

**Upstream: no issue was filed** (owner, 2026-11-22). The owner does not publish bug reports under their account. The bug is probably the cause of [DartGit-dev/git2dart#25](https://github.com/DartGit-dev/git2dart/issues/25), which was closed without a root cause. Plumo therefore carries the workaround indefinitely:
- it stays isolated in the adapter;
- it stays pinned;
- it stays covered by regression tests.

Each git2dart upgrade checks, through section 2's gate, whether a release has fixed status on its own. Only then does the workaround go. The compare-and-swap call stays until git2dart offers one.

### 4. One worker isolate per repository

- Every git2dart call runs in a long-lived worker isolate that opens the repository and owns its native handles (slice 8). The UI isolate never calls git2dart.
- **Commands are serialized by the owning side.** Shutdown finishes the running command and cancels the queued ones. If the worker dies, its commands fail and a new worker reopens the repository.
- **Long work is split into commands** (for example, staging in batches) so that progress can be reported and cancellation takes effect between batches. Staging a whole vault takes seconds to tens of seconds on Windows.
- **Fetch:** M6 wires libgit2's transfer-progress callback, so a user can cancel it; push is not cancellable once started (below). A status call is not cancellable, and does not need to be: it takes 16–65 ms.
- **Cancellation, transport timeouts, and an overall deadline are distinct** (owner, 2026-11-28). A running libgit2 call generally cannot be interrupted.
  - **Cancellation of fetch:** a transfer-progress callback that reports cancellation stops the fetch only at libgit2's next callback; phases that make no callback cannot be cancelled. With git2dart, the callback reports it by throwing, and git2dart returns libgit2's error value (M6 slice 2). M6 tests fetch cancellation on its own (refs unchanged, a retry completes) and documents the phases that cannot be cancelled.
  - **Push is not cancellable once it starts** (owner, 2026-11-28). git2dart does not wire the push-transfer callback, and Plumo adds no raw push binding for it. Cancel works only before the native push starts, and sideband progress is never used to cancel.
  - **Uncertain push outcomes:** a transport failure after a push started is reported as uncertain, not failed. Plumo records it and fetches before any retry: the intended commit on the remote is success, the expected old tip is a retry, anything else a new sync step. It never retries an uncertain push blindly.
  - **Transport timeouts:** M6 configures finite, nonzero timeouts for connection establishment and for server reads and writes. They bound waiting on the network only: they are not an operation deadline, they do not necessarily bound a credential callback, and they do not guarantee that every running native operation is interrupted. Whether they cover the TLS handshake is measured on both platforms, not assumed.
  - **Credential callbacks** never block on the UI or on unbounded application work.
  - **No overall operation deadline** is promised unless the implementation can enforce it.
  - **Measured in M6 slice 2** (both options at 3 s): on Android every stall ends at 3.0 s, and an unresolvable name fails at once. On Windows, upstream 1.9.7's WinHTTP transport ignored both options (resolve, send, and receive were infinite): an unreachable address took 21 s, and a silent server or a stalled TLS handshake blocked for many minutes. With Plumo's patch (section 8), every case ends after about 3.9 s: connect, silent server, partial response, stalled TLS handshake, and name resolution. A stalled upload ends at the send timeout once the connection's buffers are full. The figures are in `docs/09-milestones.md`, M6.

### 5. Repository configuration Plumo pins

On every repository it creates or opens, Plumo sets:
- `core.autocrlf=false`, and `core.ignorecase` matching the file system (slice 2);
- no hooks, no filters, no LFS (none configured; libgit2 runs no hooks).

Every commit Plumo makes has `Plumo <sync@plumo.invalid>` as author and committer, and a fixed message with no user or device identifier (owner, 2026-11-28; the formats are in `docs/09-milestones.md`, M6, decision 2).

It also:
- opens by Git directory only, never by searching (ADR-015, section 1);
- stages only the vault's own paths (ADR-015, section 7).

### 6. Errors

- Every git2dart call is wrapped: an empty libgit2 message is replaced by what was being done.
- **Failures are classified first from the error class** (libgit2's `GIT_ERROR_SSL`, `_NET`, `_OS`, `_HTTP`, `_AUTH`) and HTTP status codes, then from the text, with host names and port numbers taken out (slices 4 and 8 found both pitfalls).
- **A dropped connection is reported as a connection failure, not a certificate failure.** The same cut arrives as a network, TLS, or unrecognized error depending on the platform.
- **After a push, the push-update-reference result is checked.** Success without it is not success.

### 7. TLS

- **Certificate verification is never disabled** (owner, 2026-11-22). No setting, build flag, debug mode, or test turns it off, and the certificate callback never accepts a certificate the platform refused.
- **Windows:** libgit2 uses the operating system's TLS and certificate store.
- **Android, first release:** the CA bundle shipped with git2dart_binaries. It is refreshed only with a package update, which is part of the upgrade gate (section 2).
  - **How the app applies it** (M6, 2026-11-29): the composition root extracts the bundle once at startup (`androidCaBundle()` in the Git adapter, through git2dart_binaries' `AndroidSSLHelper`). It hands the path to `GitSyncBackends`, and each worker sets it with `Libgit2.setSSLCertLocations` before its first transfer.
  - Without it, libgit2 on Android trusts no root and refuses every certificate, which fails closed. `integration_test_network/tls_roots_test.dart` checks the 148 roots, and that a public HTTPS remote is trusted with them. A control run without the bundle was refused.
- **Known limitation, Android, accepted for the first release (owner, 2026-11-22):** user-installed and enterprise roots are not trusted. Pointing libgit2 at Android's system certificate folder is possible in principle (`GIT_OPT_SET_SSL_CERT_LOCATIONS`) but was not validated. It is a later item, and verification stays on in any change.

### 8. Packaging

- **Android:** the app ships only the ABIs it supports, and the Gradle excludes for the plugin's prebuilt libraries do the same in Plumo's build (slice 4). Release builds carry the INTERNET permission, which Flutter's template grants only to debug builds.
- **Windows:** the DLLs ship beside the executable. **libgit2.dll is Plumo's own build** (owner, 2026-11-28): libgit2 1.9.7, the same release, with one patch so that WinHTTP honors the transport timeouts (section 4). Built reproducibly by `native/libgit2-windows/build.ps1` from pinned sources and committed with its SHA-256; the Windows build replaces the plugin's copy and stops if the hash does not match. libssh2 and OpenSSL stay git2dart_binaries' own. Details in `native/libgit2-windows/README.md`.
  - **Deferred to M7 as a hard prerequisite** (owner, 2026-11-29). M6 reaches no hosted remote: `SyncServices` refuses every binding whose remote is not a repository on this device. So M6's acceptance does not rest on the patch, and the patch stays in the tree as built.
  - No hosted sync on Windows ships until M7 has validated the patched DLL against the hosted provider: every stall case ending near its timeout, TLS verification on, and the build's hash check.
  - **Runtime check** (owner, 2026-11-29): at startup Plumo hashes the libgit2 binary the process actually loaded (found from the loaded module, not from a path it assumes) and compares it with the committed SHA-256. A mismatch refuses hosted remotes on Windows only; local remotes keep working. It is a **compatibility check, not a security boundary**: it makes sure that what runs is the build whose timeouts were validated, and does not defend against anyone who can replace files beside the executable.
- **License notices** for libgit2, OpenSSL, libssh2, git2dart, and git2dart_binaries appear in the app's licenses page. Whether the plugin registers them with Flutter's `LicenseRegistry` was not checked; M6 verifies it and adds them if needed.

### 9. Fallback

- **If git2dart stops being maintained or blocks a fix,** Plumo binds the few libgit2 calls it uses itself, through `ffigen` over libgit2's headers. It reuses git2dart_binaries' builds while they exist, then builds libgit2, OpenSSL, and libssh2 in its own CI.
- **The adapter's surface is the measure of that cost:**
  - init, open, and set the working directory;
  - config;
  - index add and remove, write the tree, reset paths;
  - commit create, reference create matching, reference delete;
  - merge base, diff with find-similar, blob lookup;
  - remote fetch and push with callbacks;
  - status.

## Consequences

- Plumo gains a native dependency on Windows and Android (about 6.5–8 MB uncompressed per ABI) and bundled cryptography whose updates arrive through a third-party package.
- **The status path depends on a git2dart internal** for as long as git2dart is unfixed; no upstream report was made. Any git2dart upgrade can break it; section 2's gate exists for that.
- **Everything Git runs off the UI isolate.** Fetch is cancellable through its callback; a started push is not. Whole-vault staging and the first fetch need progress UI.
- **Android TLS trusts a fixed public-root bundle.** Users behind an enterprise TLS proxy cannot sync on Android in the first release.
- **The merge stays Plumo's**, so libgit2's merge behavior never reaches users (ADR-006).

## Alternatives considered

- **git_dart.** Its strengths:
  - no native code;
  - the platform trust store on Android;
  - cancellable status;
  - faster commit creation;
  - a cleaner license.

  Not adopted for the first release because:
  - its defects sit in core behavior (case-only names on Windows, the last-file deletion);
  - its defaults are unsafe for vaults (hooks run, upward discovery, preemptive credentials, a global HTTP client);
  - status, the most frequent sync operation, is about ten times slower, and whole-vault operations are 3–25 times slower;
  - it uses more memory;
  - it is a single-author project only months old.

  Its adapters stay in the spike. Plumo would revisit it if the defects of slice 2 are fixed upstream, safe defaults are available, and it shows a maintenance record. The ports of section 1 keep that switch confined to the adapter.
- **An own libgit2 binding now.** Correct and fully in Plumo's hands, but it means building and signing native libraries and keeping OpenSSL current for two platforms from day one. Kept as the fallback (section 9).
- **gitoxide, libgit2dart, dart_git, and a Git executable:** rejected in slice 1 for the reasons above.
- **No Git (reopening ADR-003):** not needed. Every M5 criterion was met by git2dart, with its status workaround.

## Validation

- **Windows 11 x64:**
  - `flutter test` in `spikes/git_backend/` (209 tests, 26 opt-in or host-dependent skips);
  - the release probe (`lib/main_probe.dart`): `RESULT: PASS`;
  - real-kill tests against the release executable.
- **Android, API 37 emulator:**
  - x86_64 debug integration tests;
  - an ARM64-only release APK under `libndk_translation`: the Dart VM is `android_arm64`, and `RESULT: PASS` for the local matrix, TLS on the main isolate and in workers, the private-repository checks (slice 4), and the 2k/5k benchmarks.
- **Not validated:**
  - a physical arm64 device (M8, pre-release);
  - timings on ARM hardware;
  - Android's system trust store for libgit2;
  - revoked and expired tokens;
  - license-notice registration;
  - the 16 KB page-size images;
  - cancelling a fetch through its progress callback (M6 tests it);
  - vaults over 5,000 notes or with large attachments.

## Owner's decisions (2026-11-22)

- **git2dart is selected** as the first Git backend.
- **The isolated libgit2 workarounds are accepted** (section 3), with pinned dependencies and tests (section 2).
- **No upstream issue is filed** (section 3; owner, later on 2026-11-22). The workaround stays isolated, pinned, and covered by regression tests. This does not block accepting this ADR.
- **The bundled Android CA bundle's limitation is accepted** for the initial release (section 7).
- **TLS verification is never disabled** (section 7).
