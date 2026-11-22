# 06 — Synchronization, Git, Hosting, and Authentication

## Product requirement

Synchronization is built into the note application. The user should not install or configure a separate sync utility. Offline editing must work; sync can be manual first and automatic later.

The visible feature is **Sync**. Git is the initial implementation candidate, not the product's identity.

## Separate the concerns

Do not create one class that does everything. Keep these responsibilities distinct:

1. **Sync coordinator** — orchestrates a sync operation and publishes state/progress.
2. **Local repository adapter** — performs Git repository operations against the local working tree.
3. **Remote transport/authentication** — authenticates Git network operations and manages credentials.
4. **Hosting provider API** — lists/creates repositories and obtains provider metadata (GitHub-specific initially).
5. **Account/authentication service** — handles browser authorization, token lifecycle, and secure storage.
6. **Vault/workspace mapping** — maps logical vaults to paths inside a repository/sync workspace.

GitHub is not Git. Git can work with GitHub, GitLab, Gitea, Forgejo, or a self-hosted remote as long as the Git transport and credentials are supported. Creating a repository is provider-specific and should not be required to sync with an already existing Git remote.

## Git workflow

A safe conceptual workflow is:

```text
Preflight / save editor buffers
  -> create stable local snapshot
    -> fetch remote refs and objects
      -> identify local / remote divergence and common base
        -> merge compatible changes
          -> preserve unresolved conflicts
            -> apply results safely
              -> create merge/sync commit
                -> push conditionally
                  -> update sync status
```

**The validated order** (M5) and its crash recovery are specified in `docs/18-sync-record-and-recovery.md`; the diagram stays as an overview. See `docs/16-conflict-resolution.md` for the application-level merge policy and recovery requirements.

Potential considerations:
- first clone vs first push
- empty remote vs remote with existing content
- branch selection/default branch
- local and remote divergence
- non-fast-forward push
- uncommitted changes
- app-generated commits and author identity
- file renames/deletions
- ignored files and app metadata
- remote authentication expiry/revocation
- cancellation and network interruption
- large binary assets and Git repository growth

Prefer a simple single-branch model for the initial release. Do not expose branch management unless a real user requirement appears.

## One repository or one repository per vault?

The owner prefers the possibility of one repository containing multiple vault folders, because creating/configuring a separate remote for every vault feels tedious.

Model the concept explicitly:

- `Vault`: a logical note collection.
- `SyncWorkspace`: a local/remote Git working tree that can contain one or more vaults.
- `VaultSyncBinding`: maps a vault to a relative directory inside a sync workspace.

Example:

```text
notes-workspace/           # Git root
  Personal/                # vault A
  Work/                    # vault B
  RPG/                     # vault C
```

Trade-offs:
- One repository/account setup can synchronize many vaults.
- All included vaults share one repository history, permissions, remote, and backup lifecycle.
- Sharing one vault independently becomes harder.
- Adding a pre-existing vault outside the workspace requires import/move or a carefully designed mapping/copy mechanism.
- A single sync failure affects the workspace rather than one vault.
- Android storage and repository-root placement become more important.

**Decided in ADR-015 (accepted 2026-11-22):** one repository per vault, its Git directory outside the vault, and no shared workspace. One remote with a branch per vault stays an option, and M7 decides the default. The comparison is in M5 slice 3. The discussion below is kept for context.

**Original recommendation:** preserve the abstraction so both models are possible, but do not prematurely implement complex folder mappings. Prototype the simple workspace root containing multiple vault directories. Compare it against one repository per vault and decide before the sync UI is finalized. It may be simpler to start with one repository per sync workspace and allow multiple vaults beneath it than to make each vault independently map arbitrary folders into a shared remote.

## Git library candidates

**Decided in ADR-014 (accepted 2026-11-22):** git2dart (libgit2), behind Plumo's own ports; git_dart was not adopted. The evidence is in `docs/spikes/M5-git-backend.md`. The original notes are kept below.

Candidates discovered during documentation preparation:

- `git2dart`: Dart/Flutter bindings to libgit2 through FFI. Its current package page advertises Windows and Android support, with prebuilt native binaries. This is a promising candidate for a native Flutter app, but it must be validated in release builds on actual target architectures and storage locations.
- `git_dart`: a pure-Dart Git implementation advertising clone/fetch/push and browser support. It may simplify cross-platform distribution, but it is comparatively new and must be evaluated for performance, Git protocol coverage, merge behavior, repository interoperability, and maintenance maturity.

Do not select solely from package descriptions. Build a proof of concept that:
1. Initializes/opens a local repository.
2. Commits files.
3. Clones a private test repository.
4. Fetches and pushes over HTTPS.
5. Authenticates securely.
6. Handles a non-fast-forward update and a merge conflict.
7. Builds and runs on Windows x64 and Android arm64 release builds.
8. Works with the chosen vault storage location.

A native Git executable may be convenient on Windows but cannot be assumed to exist on Android. Bundling Git or libgit2 carries packaging and update responsibilities.

## GitHub repository provisioning

GitHub exposes APIs to list repositories and create a repository for the authenticated user. Repository creation for private repositories requires sufficiently broad repository permissions/scopes. The precise authorization model must be chosen deliberately and explained to the user.

User experience target:
- “Connect GitHub”
- authorize in an external browser
- return to the app
- choose “Create new sync workspace” or “Connect existing repository”
- choose private/public if creating (private should be the default recommendation)
- complete initial sync

Do not force the user to visit GitHub to manually create a repository for the common path, but always support connecting an existing Git remote.

## Authentication and security

**Decided in ADR-017 (accepted 2026-11-22):** a public GitHub App with the device flow; there is no callback or redirect and no client secret. Where the text below differs, ADR-017 applies.

Native desktop/mobile clients are public clients: an embedded client secret cannot be kept confidential. Never ship a GitHub OAuth client secret or a personal access token in the application binary or source repository.

Use an external user-agent (system browser / secure browser tab) rather than collecting the provider password in an embedded web view. Prefer authorization code with PKCE when supported by the selected GitHub app/auth flow. A loopback redirect may suit desktop. Android typically needs a verified app-link or a carefully registered redirect/callback strategy. Device authorization is a possible fallback but should not be selected casually; follow current provider guidance.

Store access/refresh credentials using platform-secure storage (Windows credential protection and Android Keystore-backed storage through an appropriate Flutter plugin). Tokens must not be written into the Markdown vault, Git history, logs, crash reports, or ordinary preferences.

The Git transport needs a way to obtain a token without exposing it to UI or serializing it into remote URLs. Ensure credentials are redacted from diagnostics.

A GitHub OAuth App may request broad scopes such as `repo` to create private repositories; this has security and user-consent implications. Consider whether a GitHub App with narrower repository permissions or a small token broker/backend is appropriate if permission minimization becomes important. Do not build a backend merely to avoid making this decision; validate what GitHub's current native-client flow supports.

## Conflict policy

Conflict handling is a first-class application subsystem. Do not treat it as merely displaying Git conflict markers. **The canonical specification is `docs/16-conflict-resolution.md`**, with conflict copies in ADR-018; this section is a summary.

- Automatically combine one-sided and non-overlapping changes where the common base makes the result unambiguous.
- Preserve both versions for overlapping/ambiguous edits and present a friendly conflict UI.
- Never silently use last-write-wins or choose `ours`/`theirs` based on which device initiated sync.
- A follow-up enhancement should safely merge concurrent appends to the same Markdown file when both local and remote versions preserve the common base byte-for-byte as a prefix and only add unambiguous suffixes.
- The append ordering must be deterministic on all devices. Commit timestamps can be used as a best-effort hint, but they are not a globally reliable clock; use a stable revision ID as a tie-breaker and document the limitation.
- Preserve base/local/remote snapshots until the resolution is durably applied. Write resolved files atomically where supported and keep recovery information across process death.
- A conflict in one file should not unnecessarily block synchronization of unrelated files.

Do not rely on Git's built-in `union` merge driver for the product's general policy: the Git documentation warns that line order can be random. Do not make Git custom merge drivers the primary architecture; they are configured in Git-specific local config and make the same behavior harder to guarantee across packaged Windows/Android clients.

The app-level merge algorithm must not depend on Git. Git can provide common-base content through repository history. A non-Git backend must provide a common base/revision history or the application must maintain a local last-synced base snapshot. An ETag/current-version token alone detects remote changes but does not provide the content needed for a three-way merge. If no base is available, report an unresolved conflict rather than guessing.

The detailed merge tiers, append preconditions, user experience, backend contract, recovery model, and test matrix are specified in `docs/16-conflict-resolution.md`.

## Automatic sync

Start with explicit manual sync. Later consider automatic sync triggers:
- after an edit has been saved and a debounce interval elapses
- on app launch/resume
- user-configured periodic sync, subject to Android background execution limits

Automatic sync must be cancellable, retry with backoff, avoid running multiple concurrent syncs for one workspace, and never block editing. The app should clearly distinguish “saved locally” from “synced remotely”.

## Sync-provider abstraction

The rest of the application should depend on a stable sync contract, not Git-specific commands. Keep the interface minimal and outcome-oriented: configure/connect a workspace, perform sync, inspect status, expose remote version/base information where supported, conditionally publish changes, and disconnect. Do not try to make every future sync mechanism look exactly like Git; WebDAV or a custom API may have different semantics.

Keep backend transport/revision handling separate from the application-level `MergeEngine`. The merge engine should operate on base/local/remote snapshots and return either a safe merged result or a conflict description. A replacement backend may require changes to workspace persistence and its base-snapshot strategy, but it should not require rewriting the editor, Markdown rendering, or note navigation. See `docs/16-conflict-resolution.md`.
