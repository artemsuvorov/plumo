# ADR-017: GitHub authentication and repository provisioning

- Status: Accepted (2026-11-22, by the owner). Proposed 2026-11-22 as the M7 design; revised the same day with the owner's decisions (below), then accepted. **Amended 2026-11-29** with the owner's M7 decisions and refinements (below), when the M7 plan was approved. No GitHub App is registered yet; implementation and the validations in section 9 are M7's.
- Date: 2026-11-22
- Resolves: D-04 (GitHub auth model) and D-05 (callback strategy) in `docs/12-open-decisions.md`.
- Leaves open: nothing of its original open decisions (all three were decided on 2026-11-29, below). The name of the project organization is chosen when the app is registered.
- Related: ADR-003 (Git first), ADR-006 (merge engine; a sync must be safely repeatable), ADR-015 (sync layout), ADR-016 (data root; credentials never there), ADR-014 (Git backend: git2dart, accepted 2026-11-22), `docs/06-sync-git-auth.md`, slice 4 of `docs/spikes/M5-git-backend.md`.
- Sources: official GitHub documentation, read on 2026-11-22 (numbered list at the end). GitHub changes these pages. M7's re-read (2026-11-29) could not be done from the development environment, where docs.github.com is not reachable to the agent; the 2026-11-22 reading stands, and M7's behavior tests (slices 7 and 10) check it against GitHub itself.

## Owner decisions (2026-11-22)

1. Device flow is the preferred flow for the native app, with GitHub's conflicting guidance and the phishing risk documented, and UX safeguards (section 1).
2. GitHub documents user access tokens for HTTPS Git with the Contents permission; M7 still validates this at runtime with both Git backends (section 4).
3. Repository creation uses the **Repository creation: write** permission, not Administration: write, for personal and organization repositories (section 3).
4. Installing the app on an account and authorizing the user are distinct steps (section 2).
5. The GitHub App is **public**, for general Plumo distribution, preferably owned by a Plumo project organization (section 3).
6. No Administration: write solely to set a default branch; M7 prototypes creating an empty repository and pushing Plumo's intended initial branch first (section 5).
7. Refresh-token rotation is serialized, credentials are persisted atomically, and a crash during refresh has a defined recovery (section 6).
8. Disconnecting Plumo, revoking the user's authorization, and uninstalling the app are three different actions (section 7).

## Owner decisions for M7 (2026-11-29)

The M7 plan (`docs/09-milestones.md`, M7) was approved with its eight decisions and these refinements:

1. **Repositories are created explicitly private** (`private: true` in every creation request, never omitted), and Plumo **persists the repository's immutable numeric ID** beside its URL (section 3). Permissions are not broadened for organization creation without first validating the minimum required set.
2. **Windows Credential Manager** with `CRED_PERSIST_LOCAL_MACHINE`; the 2,560-byte blob limit is accounted for. The complete token pair is stored in one entry, with **no file or plaintext fallback** (section 6).
3. **Accounts are identified by the immutable numeric GitHub user ID;** the login is only for display (section 6).
4. **The device flow requests `offline_access`.** No client secret and no private key in the app. Refresh is serialized, a rotated pair is persisted together, and an interrupted rotation is Reconnect required (sections 1 and 6).
5. **The DLL hash check** looks at the libgit2 binary actually loaded and gates hosted Windows sync only. It is a compatibility check, not a security boundary (ADR-014, section 8).
6. **Dedicated, disposable test credentials;** no secret in Git or in logs (section 9).
7. **A local disconnect never claims to revoke** Plumo's authorization on GitHub (section 7).
8. **A project-owned GitHub organization owns the app** (section 3; open decision 2).
9. **The remote layout default is one private repository per vault** (open decision 1).
10. **The client ID and the app's slug are non-secret build configuration** (`--dart-define`), read only in the composition root (open decision 3).
11. **git_dart is not validated:** ADR-014 did not adopt it, and section 9's validations use git2dart only.

## Context

The owner's intended experience: the user connects GitHub through browser authorization using the GitHub App device flow, without creating a personal access token; Plumo stores and refreshes the credentials securely; the user picks an existing repository or Plumo creates a private one; Plumo configures the remote and handles Git authentication without the user seeing it.

Evidence from the M5 spike (slice 4, with a fine-grained personal access token, not a GitHub App token):

- GitHub makes the first branch pushed into an empty repository its default branch, and then refuses to delete it.
- A token without Contents is refused with HTTP 403 on clone; the REST API's `X-Accepted-GitHub-Permissions` header named what was missing (`contents=read`).
- git_dart sends credentials with every request; git2dart only when the server challenges.
- Plumo's Android release manifest has no INTERNET permission yet (M6 adds it).

## 1. Device flow

### What GitHub documents [1] [7]

- The app registration's **Enable Device Flow** setting must be on: "Before you can use the device flow, you must first enable it in your app's settings." Otherwise the token endpoint returns `device_flow_disabled`.
- Plumo calls `POST https://github.com/login/device/code` with `client_id`. The response has `device_code`, `user_code` (8 characters with a hyphen), `verification_uri` (`https://github.com/login/device`), `expires_in` (default 900 seconds), and `interval` (default 5 seconds).
- The user opens the verification page, signs in if needed, enters the code, and approves. The consent page asks to verify the user's identity, know which resources the user can access, and act on the user's behalf [8].
- **Plumo sends `scope=offline_access` with the device-code request** (owner, 2026-11-29). GitHub Apps do not use OAuth scopes, and whether GitHub returns a refresh token is decided by the app's "Expire user authorization tokens" setting (section 3), so the parameter is a statement of intent, not what makes refresh work. What makes it safe is the check on the result: **a token response without `refresh_token`, `expires_in`, and `refresh_token_expires_in` is refused** as an app configuration error, and nothing of it is stored. Plumo never keeps a non-expiring token. Slice 10 confirms on GitHub that the parameter is accepted; if GitHub ever rejects it, that is a material change to raise with the owner, not a silent removal.
- Plumo polls `POST https://github.com/login/oauth/access_token` with `client_id`, `device_code`, and `grant_type=urn:ietf:params:oauth:grant-type:device_code`, never faster than `interval`.
- Poll results: `authorization_pending` (keep polling); `slow_down` (5 seconds are added to the interval, and the response carries the new `interval`, which Plumo uses from then on); `expired_token` (the page also calls it `token_expired`; request a new code); `access_denied` (the user cancelled); `incorrect_device_code`; `incorrect_client_credentials`; `unsupported_grant_type`; `device_flow_disabled`; `unverified_user_email`. Unknown codes are a failed attempt with a retry offer, never a crash.
- The device flow takes the client ID only, and tokens it produces refresh without a client secret [2]. **Plumo needs no client secret anywhere.** The client ID is public; anyone can reuse it to start a device flow that shows Plumo's name, so nothing may trust it as proof of the caller [5].

### Conflicting guidance and the phishing risk

GitHub's pages disagree. The token-generation page says CLI tools and "desktop applications should use the device flow" [1]. The best-practices page says not to enable device flow except in constrained environments (CLIs, IoT devices, headless systems), and prefers authorization code with PKCE, because the device flow has no redirect URI and "an attacker can use the device flow to remotely impersonate your app as part of a phishing attack" [5].

The attack: someone requests a code with Plumo's public client ID and persuades a victim to enter it at `github.com/login/device`. The victim sees a genuine GitHub page asking to authorize Plumo, and the attacker's poll receives the victim's token, with Plumo's permissions on the repositories where Plumo is installed for the victim.

Why Plumo still prefers the device flow: GitHub's web flow requires `client_secret` at the code exchange even with PKCE [1], and a native app "cannot secure your client secret" and has to ship it [5]. The device flow needs no secret at all and no redirect or callback on Windows or Android (D-05). The phishing risk is real but needs the user to enter a code that someone else gave them; Plumo cannot stop that outside the app, so it minimizes the damage and teaches the safe habit.

### UX safeguards

- **Only codes Plumo started.** The code appears only after the user pressed Connect in Plumo, on the same screen, with the device name. Plumo never accepts, imports, or displays a code from a link, a file, a clipboard, or a note.
- **Say the rule on the screen:** "Enter this code only on github.com/login/device, and only because you just pressed Connect in Plumo. Never enter a code someone sent you." The verification URI is shown as text, opened in the system browser (never an embedded web view), and checked to be exactly `https://github.com/login/device` before Plumo shows or opens it; anything else aborts the flow.
- **Short-lived and visible:** a countdown to `expires_in`, a Cancel that stops polling, and a new code for every attempt. Plumo never reuses a code.
- **Confirm afterwards:** after approval Plumo shows the GitHub login it connected (`GET /user`) and asks the user to confirm it is their account before any repository is linked.
- **Least privilege limits the damage:** the app requests only the permissions in section 3, and recommends installing on "Only select repositories", so a phished token reaches only the repositories the victim gave Plumo.
- **Help text** on how to review and revoke Plumo under GitHub's Authorized GitHub Apps settings (section 7).

## 2. Installation versus authorization

These are two separate grants on GitHub [8] [17]:

- **Installation** is done on an **account** (the user's personal account or an organization). The installer chooses **All repositories** or **Only select repositories** and approves the app's repository permissions for that account [13]. On an organization, an organization owner installs or approves it; repository administrators can add their repositories to an existing installation [18]. An installation by itself gives Plumo nothing on the device: Plumo never uses installation tokens, because they need the app's private key [5].
- **Authorization** is done by a **user** in the device flow. It lets Plumo act on that user's behalf with a user access token.
- "You can install a GitHub App without authorizing the app. Similarly, you can authorize the app without installing the app" [8].
- The user token reaches only what **both** grants allow: it "only has permissions that both the user and the app have", and only resources both can access [1]; "The app can only access resources in an account where it is installed" [12]. A user who authorized Plumo but has no installation on their account can reach none of their repositories through Plumo; a repository outside an "Only select repositories" installation is invisible to Plumo even if the user owns it.
- Plumo lists what the token can reach with `GET /user/installations` and `GET /user/installations/{installation_id}/repositories` [1] [14]. This is the picker's data source; `GET /user/repos` would list repositories the token cannot use.

**New repositories.** "If the app creates any repositories, the app will automatically be granted access to those repositories as well" [13], and "Your app is automatically given access to repositories it creates" [16]. A repository Plumo creates with the user token therefore joins the installation on its owner account even under "Only select repositories". M7 confirms this at runtime (section 9); if it does not hold for user-token creation, Plumo shows the installation settings link instead of failing at the first sync. A repository the user creates outside Plumo must be added to the installation by the user (or an organization owner or repository administrator) before Plumo can see it. (Adding it from Plumo through `PUT /user/installations/{installation_id}/repositories/{repository_id}` would need another permission and repository admin rights [6] [14]; this proposal does not request it.)

**Updated permissions.** If a later Plumo version requests more permissions, installers are notified and must approve; until they do, the app keeps its old permissions [19]. Plumo then shows "Approve Plumo's updated permissions on GitHub" for the affected installation.

## 3. App registration and permissions

**Registration.** A **public** GitHub App, so any GitHub user or organization can install it; a private app "can only be installed on the account that owns the app" [15]. Public does not mean listed in the Marketplace. **The owner is a project-owned GitHub organization** (owner, 2026-11-29), not a personal account, so ownership can be shared and outlive one person. Registration settings: Enable Device Flow on; Expire user authorization tokens on (GitHub "strongly recommends" it [7]); no client secret generated for Plumo's use, no private key used on devices; no webhook needed (GitHub sends a `github_app_authorization` event on revocation [1], which Plumo does not need). Nothing is registered by this ADR.

**Repository permissions (least privilege):**

| Permission | Access | Why |
| --- | --- | --- |
| Contents | read and write | Git clone, fetch, and push over HTTPS with a user or installation token [16]. |
| Metadata | read | `GET /user/installations/{installation_id}/repositories`, repository lookups [6]. |
| Repository creation | write | `POST /user/repos` and `POST /orgs/{org}/repos` [6]. |

No Administration, no account permissions, no organization permissions, no Workflows (Plumo does not write `.github/workflows`).

GitHub's guidance matches the owner's decision: "If your app only needs 'Administration' permission to create repositories, request the 'Repository creation' permission instead", which "lets your app create repositories without granting access to other repository administration features" [16]. The permissions table lists both endpoints under Repository creation: write for user and installation tokens, with the "additional permissions" mark, meaning the endpoint page has the full rules [6]; the endpoint pages describe only classic scopes [4]. M7 validates that Repository creation: write alone suffices for a user token, and reads `X-Accepted-GitHub-Permissions` if it does not.

**Personal repositories.** `POST /user/repos` with `name`, `private: true`, and `auto_init: false` (empty repository, see section 5) [4]. Requires an installation on the user's personal account. `private: true` is sent explicitly in every creation request, never left to a default (owner, 2026-11-29).

**Repository identity.** Plumo persists the repository's immutable numeric `id` from the creation or listing response, with its HTTPS clone URL, in the binding (owner, 2026-11-29). The ID, not the owner and name, says which repository a binding means: a renamed or transferred repository is found again by ID (`GET /repositories/{id}`), and the user is asked before the binding's URL changes. A repository whose ID no longer resolves is "not accessible", never silently replaced by another repository of the same name.

**Organization repositories.** `POST /orgs/{org}/repos` [4] [6], subject to all of:

- Plumo is installed on the organization (an organization owner's decision), and the user is a member.
- The organization's **Member privileges, Repository creation** policy lets members and GitHub Apps create repositories, and allows the requested visibility: owners can allow public and private, public only, or (GitHub Enterprise Cloud) private only. "Organization owners can always create any type of repository" [20].
- The token's effective rights are the intersection of the user's and the app's [1], so a member whom the policy forbids from creating repositories cannot create one through Plumo.
- Plumo always requests a private repository and never falls back to public when the policy refuses private. On a refusal Plumo says that the organization's settings do not allow it and offers to pick an existing repository instead.
- **No broader permission for organizations** (owner, 2026-11-29). If Repository creation: write turns out not to suffice for `POST /orgs/{org}/repos` with a user token, Plumo does not add Administration or an organization permission on that evidence alone: the minimum required set is first validated (from `X-Accepted-GitHub-Permissions` and a test installation) and brought to the owner. Until then, organization creation shows the refusal and offers an existing repository.

## 4. Git over HTTPS with the user token

GitHub documents it: "If you want your app to use an installation or user access token to authenticate for HTTP-based Git access, you should request the 'Contents' repository permission", and the token is used as the HTTP password, `https://x-access-token:TOKEN@github.com/owner/repo.git` [16]. Plumo uses user name `x-access-token` and the token as password, but never puts the token in the remote URL: it reaches the Git backend only through the credential callback. M7 validates clone, fetch, and push with a `ghu_` token through git2dart (ADR-014; git_dart is not adopted), on Windows and Android release builds.

**Expiry during long operations.** A Git operation authenticates per HTTP request, and a token can expire between requests of one operation (a large first clone). Plumo:

1. refreshes before each network operation when the access token expires within a margin of 30 minutes (of its 8 hours): the sync step awaits the provider's `prepare(remote)` before its fetch and before its push;
2. on an authentication failure during an operation, refreshes once and runs the step again (fetch and push are restartable; M6 requires a sync to be safely repeatable); a second rejection is Reconnect required;
3. hands the backend **one token per transfer**, resolved before the native call (amended 2026-11-29). M6's credential provider answers synchronously and never waits (M6, clarifications), and the worker resolves it once per transfer, so "a fresh token per request" is not possible without a blocking callback; the margin in point 1 keeps the token valid for the transfer instead.

## 5. Default branch without Administration

Setting a default branch through `PATCH /repos/{owner}/{repo}` needs Administration: write [6], which Plumo does not request. Instead Plumo relies on the behavior slice 4 observed: the first branch pushed into an empty repository becomes its default branch.

- Plumo creates the repository empty (`auto_init: false`), so no README commit or GitHub-chosen branch exists yet.
- Plumo's first push is the branch it intends as the default. With one repository per vault, that is the vault's branch. With a shared remote and a branch per vault, it is a small Plumo branch that holds no vault (for example `main` with only Plumo's repository marker), pushed before any vault branch, so no vault becomes the default by accident.
- If the first push fails half-way or another branch got there first, Plumo does not try to change the default; it reports the state and keeps working, since Plumo addresses vault branches explicitly and never relies on the default branch for sync.
- **M7 prototype:** create an empty private repository with a user token holding only the section 3 permissions, push the intended initial branch, and check `default_branch` through `GET /repos/{owner}/{repo}`. Also check what a clone of an existing repository with a different default branch does.

Existing repositories keep whatever default branch they have; Plumo does not change it.

## 6. Tokens, refresh, and credential storage

### What GitHub documents [1] [2] [9]

- User access tokens (`ghu_`) expire after **8 hours** (`expires_in` 28800); refresh tokens (`ghr_`) after **6 months** (`refresh_token_expires_in` 15897600).
- Refresh: `POST https://github.com/login/oauth/access_token` with `client_id`, `grant_type=refresh_token`, `refresh_token`; `client_secret` is required "unless the user access token was generated using the device flow".
- Rotation: "Once you use a refresh token, that refresh token and the old user access token will no longer work."
- `bad_refresh_token`, or an expired refresh token, means the user runs the device flow again.
- OAuth App tokens, by contrast, are scope-limited and long-lived by default, and private repository creation would need the broad `repo` scope [3] [4].

### Storage

- Only platform secure storage, **with no file or plaintext fallback** (owner, 2026-11-29). If secure storage is unavailable, Connect fails with that reason and nothing is stored.
  - **Windows:** Plumo's own small adapter over Credential Manager (`CredWriteW`, `CredReadW`, `CredDeleteW`; a generic credential; `CRED_PERSIST_LOCAL_MACHINE`, so it stays on this machine and never roams with a profile). It does not use flutter_secure_storage_windows, which writes encrypted files into a folder the plugin chooses. **The blob limit** (`CRED_MAX_CREDENTIAL_BLOB_SIZE`, 2,560 bytes) is checked before every write: the encoded record is compact JSON with no padding (a GitHub token pair is a few hundred bytes), and a record over the limit is refused as an error, never split across entries or truncated.
  - **Android:** flutter_secure_storage 11.2.0 (Keystore-backed encryption of an app-private entry), as **Plumo's patched copy** (owner, 2026-11-29; `third_party/flutter_secure_storage/PLUMO.md`): every write and deletion is a checked synchronous `commit()` on the plugin's worker thread, and an unconfirmed commit is an error, never success. Upstream's `apply()` returned before the data reached the disk. `commit() == false` means persistence is unconfirmed, not that nothing was written: the process's in-memory preferences may already hold the change. So the store then refuses every call for the rest of the process, the provider uses no token and deletes nothing, and a restart lets the disk decide (`docs/09-milestones.md`, M7).
- **Accounts are identified by the immutable numeric GitHub user ID** (owner, 2026-11-29), from `GET /user`'s `id`. The login can change and is kept only for display. The entry's name carries the ID: `Plumo/github/<id>`.
- Never in the vault, `.plumo/`, the app data root (ADR-016), Git config, remote URLs, the registry, preferences, logs, crash reports, or exception text. The data root's sync area holds only a non-secret account reference (provider, GitHub user ID, login) so a binding finds its credential.
- **One record per device and account**, stored as **one secure-storage entry**: access token, its expiry, refresh token, its expiry, and a generation number. The access and refresh tokens are never stored in separate entries, so a write replaces the whole pair or nothing. Both platforms write one entry in one call (`CredWriteW` replaces a credential's blob as a whole; flutter_secure_storage writes one key). A record that does not decode is treated as no record: Reconnect required.

### Serialized refresh

Rotation means two concurrent refreshes with the same refresh token sign the user out: the first succeeds, the second gets `bad_refresh_token`, or the second wins and the first caller's pair is dead.

- One `GitHubCredentialProvider` per account owns all refreshes. Callers that need a token while a refresh runs await the same in-flight refresh; there is never a second request.
- Across processes (two Plumo processes on Windows share the same per-user secure storage), the provider takes a per-account cross-process lock (a named mutex on Windows; Android runs one process). After taking the lock it re-reads the stored record: if the generation changed, another process already refreshed, and it uses that record instead of refreshing.
- Order inside the lock: send the refresh request; on success, persist the new record (generation + 1) and confirm the write; only then release the lock and hand out the new access token. The old pair is never used again once the request has been sent.

### Crash during refresh

The dangerous window is after GitHub has issued the new pair (which already invalidated the old one) and before Plumo has persisted it. Plumo cannot recover a pair it never stored, so it makes the window small, detectable, and harmless to data:

- Before sending the refresh, Plumo writes a small "refresh started" marker (generation and time, no secret) into secure storage next to the record.
- On start, if the marker exists and the record's generation is unchanged, the refresh's outcome is unknown. Plumo tries the stored refresh token once: success means GitHub never received or never completed the request, and the new pair is persisted normally; `bad_refresh_token` means the new pair was lost.
- A lost pair puts the account in **Reconnect required**: sync for its bindings pauses with a clear message, local notes, the local repository, and every binding stay untouched, and reconnecting with the device flow for the same GitHub user resumes sync without re-linking anything. Signing in as a different GitHub user is treated as a new account and asks before rebinding.
- Network failure or timeout during a refresh is handled the same way: the outcome is unknown until the stored refresh token is tried once.

### Token leaks and per-device tokens

- An access token is valid for at most 8 hours; a stolen refresh token is valid until one side uses it, after which the other side's copy dies. Plumo then sees `bad_refresh_token` without a crash marker, which it reports as "Your GitHub connection was used elsewhere or revoked; reconnect, and revoke Plumo on GitHub if you did not do this".
- Response to a suspected leak: revoke the authorization on GitHub (section 7), then reconnect. A token pushed to a public repository or gist is revoked by GitHub automatically [9].
- Each device runs its own device flow and holds its own tokens; credentials do not travel (ADR-016). GitHub offers no per-device revocation without the client secret (section 7), so revoking one device's access means revoking the authorization, which signs out every device of that user.
- **Redaction:** one helper used by all logging and error formatting replaces anything matching `gh[oupsr]_[A-Za-z0-9_]+` and every `Authorization` header value; tests assert that failure messages from both Git backends and the REST client contain no token.

## 7. Disconnect, revoke, uninstall

Three different actions, with different effects; the UI names them separately and never claims more than it did.

| Action | Who and where | Effect |
| --- | --- | --- |
| **Disconnect Plumo** (this device) | The user, in Plumo | Plumo deletes the device's credential record and marker from secure storage and marks the account's bindings "Not connected". Vaults, local repositories, and bindings stay; reconnecting resumes. The tokens stay valid on GitHub until they expire (access token at most 8 hours; refresh token until its 6 months run out unused) unless the user also revokes. Other devices are unaffected. **The action is named "Disconnect on this device", and neither it nor its confirmation claims to revoke anything on GitHub** (owner, 2026-11-29): the confirmation says that Plumo's access on GitHub stays until the user revokes it there. |
| **Revoke authorization** | The user, on GitHub: Settings, Applications, Authorized GitHub Apps, Revoke [10] | Every token of that user for Plumo, on every device, is revoked [9]. The installation and its repository selection stay. Plumo sees 401 and shows Reconnect required. Only the user who authorized can revoke; organization owners cannot revoke a member's authorization [10]. |
| **Uninstall the app** | The account owner or organization owner, on GitHub: the installation's settings, Uninstall (or Suspend to pause) [18] | Plumo loses access to that account's repositories for every user; authorizations stay, and access to other accounts with installations stays [18]. Plumo sees the repositories disappear from the installation and shows "Plumo is no longer installed on this account". |

Plumo cannot revoke tokens itself: `DELETE /applications/{client_id}/token` and `/grant` require Basic authentication with the client secret [11], which Plumo does not have. After Disconnect, Plumo offers "Also revoke Plumo's access on GitHub" and "Manage Plumo's repository access on GitHub", each opening the right GitHub settings page in the browser.

## 8. Layering behind the sync-provider abstraction

```text
UI (Connect, picker, status)  -> SyncAccountController (view model)
  -> SyncProvider port: connect / listRemotes / createRemote / credentialsFor(remote) / disconnect
     -> GitHubProvider (adapter): device flow, REST calls, permission diagnosis, GitHubCredentialProvider
        -> CredentialStore port -> platform secure-storage adapter (Windows, Android)
  -> Git transport (ADR-014 backend): receives a CredentialCallback(remoteUrl) -> (user, secret)
```

- Everything GitHub-specific (endpoints, client ID, token format, installations, error mapping, refresh) lives in the GitHub provider adapter.
- The Git transport sees only a callback that returns a user name and secret for a URL, and reports "authentication rejected" as a typed failure. It knows nothing about refresh or GitHub.
- Vault, merge engine, index, and data-root code know nothing about accounts. A plain Git remote with a user-provided credential on any host stays a supported provider; repository creation is optional in the port.
- The client ID and the app's slug are non-secret build configuration, `--dart-define=PLUMO_GITHUB_CLIENT_ID=...` and `--dart-define=PLUMO_GITHUB_APP_SLUG=...`, read only in the composition root, never a constant in domain code, so a fork or test build can use its own app (owner, 2026-11-29). A build without them shows that GitHub is not configured in it, instead of Connect.
- **The provider's credentials are prepared, then handed out:** `prepare(remote)` is async and may refresh; `credentialsFor(remote)` is synchronous and returns only what `prepare` left (section 4).

**As built after M7's manual testing (F5, owner, 2026-11-29).** Authentication, remote discovery, and synchronization are separate steps, and sync defines its own contracts:
- **`RemoteDirectory`** (`lib/features/sync/domain/remote_directory.dart`) is the discovery port: the provider's name, the `RemoteLocation`s the connected account reaches, what each holds (nothing, exactly one vault, or unusable with a reason), and access for the first transfer before a binding exists. It reads only. A `RemoteLocation` is a `HostedRemote` with the transport URL and a short name.
- **`SyncSetup`** (`lib/features/sync/application/sync_setup.dart`) makes the provider-neutral decision: upload, download into a vault that holds no file at all, reconnect, or refuse. It then runs it, reporting success only after the first push is confirmed.
- **GitHub implements it** as `GitHubRemoteDirectory`, over private installation repositories, the branch and contents APIs, and `GitHubRemoteAccess`, so the hosted-transport gate applies to setup too. Sign-in, installations, and listing or creating repositories stay in the GitHub feature and its picker.
- Sync's status words come from the provider (`RemoteAccessBlocked.providerName`, `SyncScope.providerName`), and nothing under `lib/features/sync` imports GitHub (`github_boundary_test.dart`).
- The port has no create or connect methods yet: only GitHub exists, and its UI drives those steps itself. They join the port when a second provider needs them.

**Diagnosing missing access.** On a REST 403 ("Resource not accessible by integration"), `X-Accepted-GitHub-Permissions` lists the required permissions, alternatives separated by `;` [6] [21]. Plumo maps the cases to user-facing states: repository not in the installation (link to the installation's repository access); permission not approved (link to approve updated permissions); organization policy refused creation (section 3); 401 (refresh once, then Reconnect required). Git transport 403s carry no such header, so after a Git 403 the adapter checks the repository through the REST API to tell the cases apart, as slice 4 did by hand.

## 9. To validate in M7 (both platforms, release builds)

- Clone, fetch, and push with a `ghu_` token through git2dart (not git_dart, which ADR-014 did not adopt), user name `x-access-token`, credentials only through the callback.
- `POST /user/repos` and `POST /orgs/{org}/repos` with Repository creation: write and no Administration; the new repository appears in an "Only select repositories" installation; organization policy refusals and their messages.
- An empty repository plus Plumo's intended first push sets `default_branch` as planned (section 5).
- Refresh rotation; concurrent token requests produce one refresh; an access token that expires mid-operation; a simulated crash between the refresh response and persistence leads to Reconnect required with no data change; a revoked authorization (401) and an uninstalled app.
- `X-Accepted-GitHub-Permissions` on a user-token 403.
- Secure-storage adapters on Windows and Android survive restart and app update; a lost Android Keystore key (app data cleared; Auto Backup is disabled by ADR-007) leads to Reconnect required, never a crash.
- The Android INTERNET permission in the release manifest (M6 prerequisite).
- `scope=offline_access` accepted by the device-code endpoint, and a refresh token returned (section 1).
- **Test credentials** (owner, 2026-11-29): a dedicated, disposable test GitHub account, its own installation, and disposable repositories. Developer tokens and refresh tokens for tests come from an environment variable or a git-ignored file, are read only by test code, and never appear in Git, logs, URLs, or fixtures.

### Status of these validations (2026-11-29)

Validated on release builds of both targets: the hosted-transport gate, TLS to github.com and api.github.com, the stall matrix, the secure-storage adapters across a restart (and an app update on Android), and the refresh rules against a fake GitHub, with real processes and a real kill. Against github.com with the registered app (`plumonotes`, 2026-11-29, accepted by the owner): rotation, Git clone, fetch, and push with a `ghu_` token through the callback, a wrong credential refused, repository creation joining an "Only select repositories" installation, the first pushed branch becoming the default branch (set by GitHub a few seconds after the push), and `X-Accepted-GitHub-Permissions` on a 403 (`test/hosted/github_hosted_test.dart`). Not validated: organization repository creation (skipped), and revoke, uninstall, and the user flow, which the manual release checklist covers (`docs/09-milestones.md`, M7). On Android, upstream flutter_secure_storage persisted asynchronously (`apply()`); Plumo's patched copy commits synchronously and is validated under SIGKILL after every write (`docs/09-milestones.md`, M7, "Android credential durability").

## Open decisions

1. **Remote layout default — decided (owner, 2026-11-29): one private repository per vault.** The installation grants Contents write per repository, so a separate repository is the only access boundary GitHub enforces, and on a new device the repository's name tells the user which vault it is. A shared repository with a branch per vault stays possible in the data model, with no UI in M7; how a new device lists vaults on it stays open (ADR-015, "Later").
2. **Plumo project organization — decided (owner, 2026-11-29): a project-owned organization owns the app.** Its name and owners are chosen when the app is registered.
3. **Client ID delivery — decided (owner, 2026-11-29): `--dart-define`** (section 8).

## Consequences

- No client secret, backend, or token broker exists.
- No callback or redirect design is needed on either platform; D-05 resolves to "none needed".
- The first connection has two GitHub steps (authorize, then install with repository access), and the UI must explain why.
- Plumo cannot revoke tokens server-side; it hands the user to GitHub's settings for revocation and uninstalling.
- Without Administration, Plumo never changes an existing repository's settings, including its default branch.

## Sources

Official GitHub documentation, read 2026-11-22:

1. Generating a user access token for a GitHub App — https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app
2. Refreshing user access tokens — https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens
3. Differences between GitHub Apps and OAuth apps — https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/differences-between-github-apps-and-oauth-apps
4. REST API endpoints for repositories (create for the authenticated user; create in an organization; update) — https://docs.github.com/en/rest/repos/repos
5. Best practices for creating a GitHub App — https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/best-practices-for-creating-a-github-app
6. Permissions required for GitHub Apps — https://docs.github.com/en/rest/authentication/permissions-required-for-github-apps
7. Registering a GitHub App — https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app
8. Authorizing GitHub Apps — https://docs.github.com/en/apps/using-github-apps/authorizing-github-apps
9. Token expiration and revocation — https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/token-expiration-and-revocation
10. Reviewing and revoking authorization of GitHub Apps — https://docs.github.com/en/apps/using-github-apps/reviewing-and-revoking-authorization-of-github-apps
11. REST API endpoints for OAuth authorizations — https://docs.github.com/en/rest/apps/oauth-applications
12. Authenticating with a GitHub App on behalf of a user — https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/authenticating-with-a-github-app-on-behalf-of-a-user
13. Installing a GitHub App from a third party — https://docs.github.com/en/apps/using-github-apps/installing-a-github-app-from-a-third-party
14. REST API endpoints for GitHub App installations — https://docs.github.com/en/rest/apps/installations
15. Making a GitHub App public or private — https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/making-a-github-app-public-or-private
16. Choosing permissions for a GitHub App (Administration and Repository creation; Git access) — https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app
17. About using GitHub Apps — https://docs.github.com/en/apps/using-github-apps/about-using-github-apps
18. Reviewing and modifying installed GitHub Apps — https://docs.github.com/en/apps/using-github-apps/reviewing-and-modifying-installed-github-apps
19. Approving updated permissions for a GitHub App — https://docs.github.com/en/apps/using-github-apps/approving-updated-permissions-for-a-github-app
20. Restricting repository creation in your organization — https://docs.github.com/en/organizations/managing-organization-settings/restricting-repository-creation-in-your-organization
21. Troubleshooting the REST API — https://docs.github.com/en/rest/using-the-rest-api/troubleshooting-the-rest-api
