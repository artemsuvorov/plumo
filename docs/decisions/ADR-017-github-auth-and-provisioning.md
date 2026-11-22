# ADR-017: GitHub authentication and repository provisioning (proposed M7 design)

- Status: **Proposed** (2026-11-22). This is a proposed design for M7, not an implementation commitment. Nothing here is implemented, no GitHub App is registered, and no dependency is added. Revised the same day with the owner's decisions (below), after the owner approved the overall direction; it stays Proposed until the owner marks it Accepted.
- Date: 2026-11-22
- Addresses: D-04 (GitHub auth model) and D-05 (callback strategy) in `docs/12-open-decisions.md`.
- Leaves open: the M7 default between one remote per vault and one shared remote with a branch per vault (ADR-015, section 5).
- Related: ADR-003 (Git first), ADR-006 (merge engine; a sync must be safely repeatable), ADR-015 (sync layout), ADR-016 (data root; credentials never there), ADR-014 (Git backend, to come), `docs/06-sync-git-auth.md`, slice 4 of `docs/spikes/M5-git-backend.md`.
- Sources: official GitHub documentation, read on 2026-11-22 (numbered list at the end). GitHub changes these pages; re-check them when M7 starts.

## Owner decisions (2026-11-22)

1. Device flow is the preferred flow for the native app, with GitHub's conflicting guidance and the phishing risk documented, and UX safeguards (section 1).
2. GitHub documents user access tokens for HTTPS Git with the Contents permission; M7 still validates this at runtime with both Git backends (section 4).
3. Repository creation uses the **Repository creation: write** permission, not Administration: write, for personal and organization repositories (section 3).
4. Installing the app on an account and authorizing the user are distinct steps (section 2).
5. The GitHub App is **public**, for general Plumo distribution, preferably owned by a Plumo project organization (section 3).
6. No Administration: write solely to set a default branch; M7 prototypes creating an empty repository and pushing Plumo's intended initial branch first (section 5).
7. Refresh-token rotation is serialized, credentials are persisted atomically, and a crash during refresh has a defined recovery (section 6).
8. Disconnecting Plumo, revoking the user's authorization, and uninstalling the app are three different actions (section 7).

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

**Registration.** A **public** GitHub App, so any GitHub user or organization can install it; a private app "can only be installed on the account that owns the app" [15]. Public does not mean listed in the Marketplace. The preferred owner is a GitHub organization for the Plumo project, not a personal account, so ownership can be shared and outlive one person. Registration settings: Enable Device Flow on; Expire user authorization tokens on (GitHub "strongly recommends" it [7]); no client secret generated for Plumo's use, no private key used on devices; no webhook needed (GitHub sends a `github_app_authorization` event on revocation [1], which Plumo does not need). Nothing is registered by this ADR.

**Repository permissions (least privilege):**

| Permission | Access | Why |
| --- | --- | --- |
| Contents | read and write | Git clone, fetch, and push over HTTPS with a user or installation token [16]. |
| Metadata | read | `GET /user/installations/{installation_id}/repositories`, repository lookups [6]. |
| Repository creation | write | `POST /user/repos` and `POST /orgs/{org}/repos` [6]. |

No Administration, no account permissions, no organization permissions, no Workflows (Plumo does not write `.github/workflows`).

GitHub's guidance matches the owner's decision: "If your app only needs 'Administration' permission to create repositories, request the 'Repository creation' permission instead", which "lets your app create repositories without granting access to other repository administration features" [16]. The permissions table lists both endpoints under Repository creation: write for user and installation tokens, with the "additional permissions" mark, meaning the endpoint page has the full rules [6]; the endpoint pages describe only classic scopes [4]. M7 validates that Repository creation: write alone suffices for a user token, and reads `X-Accepted-GitHub-Permissions` if it does not.

**Personal repositories.** `POST /user/repos` with `name`, `private: true`, and `auto_init: false` (empty repository, see section 5) [4]. Requires an installation on the user's personal account.

**Organization repositories.** `POST /orgs/{org}/repos` [4] [6], subject to all of:

- Plumo is installed on the organization (an organization owner's decision), and the user is a member.
- The organization's **Member privileges, Repository creation** policy lets members and GitHub Apps create repositories, and allows the requested visibility: owners can allow public and private, public only, or (GitHub Enterprise Cloud) private only. "Organization owners can always create any type of repository" [20].
- The token's effective rights are the intersection of the user's and the app's [1], so a member whom the policy forbids from creating repositories cannot create one through Plumo.
- Plumo always requests a private repository and never falls back to public when the policy refuses private. On a refusal Plumo says that the organization's settings do not allow it and offers to pick an existing repository instead.

## 4. Git over HTTPS with the user token

GitHub documents it: "If you want your app to use an installation or user access token to authenticate for HTTP-based Git access, you should request the 'Contents' repository permission", and the token is used as the HTTP password, `https://x-access-token:TOKEN@github.com/owner/repo.git` [16]. Plumo uses user name `x-access-token` and the token as password, but never puts the token in the remote URL: it reaches the Git backend only through the credential callback (git2dart) or the per-request authorization (git_dart). M7 still validates clone, fetch, and push with a `ghu_` token on both backends, on Windows and Android release builds.

**Expiry during long operations.** A Git operation authenticates per HTTP request, and a token can expire between requests of one operation (a large first clone; git_dart sends credentials on every request). Plumo:

1. refreshes before a network operation when the access token expires within a margin (proposal: 30 minutes of its 8 hours);
2. on 401 during an operation, refreshes once and restarts the operation (fetch and push are restartable; M6 requires a sync to be safely repeatable);
3. hands the backend a fresh token per request from the credential provider, so a refresh during an operation takes effect for its later requests.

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

- Only platform secure storage: Windows Credential Manager (DPAPI, per user and machine); Android Keystore-backed encryption of an app-private entry. The plugin is chosen in M7 after the usual license and maintenance check; no dependency is added here.
- Never in the vault, `.plumo/`, the app data root (ADR-016), Git config, remote URLs, the registry, preferences, logs, crash reports, or exception text. The data root's sync area holds only a non-secret account reference (provider, GitHub user ID, login) so a binding finds its credential.
- **One record per device and account**, stored as **one secure-storage entry**: access token, its expiry, refresh token, its expiry, and a generation number. The access and refresh tokens are never stored in separate entries, so a write replaces the whole pair or nothing. Where the platform API's single-entry write is not atomic, the adapter writes the new record under a second slot, then flips a small pointer entry, and deletes the old slot afterwards; a reader takes the slot the pointer names, falling back to the newest valid slot.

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
| **Disconnect Plumo** (this device) | The user, in Plumo | Plumo deletes the device's credential record and marker from secure storage and marks the account's bindings "Not connected". Vaults, local repositories, and bindings stay; reconnecting resumes. The tokens stay valid on GitHub until they expire (access token at most 8 hours; refresh token until its 6 months run out unused) unless the user also revokes. Other devices are unaffected. |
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
- The client ID is non-secret build configuration supplied through the composition root (mechanism chosen in M7), not a constant in domain code, so a fork or test build can use its own app.

**Diagnosing missing access.** On a REST 403 ("Resource not accessible by integration"), `X-Accepted-GitHub-Permissions` lists the required permissions, alternatives separated by `;` [6] [21]. Plumo maps the cases to user-facing states: repository not in the installation (link to the installation's repository access); permission not approved (link to approve updated permissions); organization policy refused creation (section 3); 401 (refresh once, then Reconnect required). Git transport 403s carry no such header, so after a Git 403 the adapter checks the repository through the REST API to tell the cases apart, as slice 4 did by hand.

## 9. To validate in M7 (both platforms, release builds)

- Clone, fetch, and push with a `ghu_` token through git2dart and git_dart, user name `x-access-token`, credentials only through the callback.
- `POST /user/repos` and `POST /orgs/{org}/repos` with Repository creation: write and no Administration; the new repository appears in an "Only select repositories" installation; organization policy refusals and their messages.
- An empty repository plus Plumo's intended first push sets `default_branch` as planned (section 5).
- Refresh rotation; concurrent token requests produce one refresh; an access token that expires mid-operation; a simulated crash between the refresh response and persistence leads to Reconnect required with no data change; a revoked authorization (401) and an uninstalled app.
- `X-Accepted-GitHub-Permissions` on a user-token 403.
- Secure-storage adapters on Windows and Android survive restart and app update; a lost Android Keystore key (app data cleared; Auto Backup is disabled by ADR-007) leads to Reconnect required, never a crash.
- The Android INTERNET permission in the release manifest (M6 prerequisite).

## Open decisions

1. **Remote layout default (open for M7, ADR-015 section 5):** one private repository per vault, or one shared repository with a branch per vault. The installation grants Contents write per repository, so a separate repository is the only access boundary GitHub enforces; a shared repository needs one setup. For a shared remote, how a new device lists vault names without fetching every branch also stays open.
2. **Plumo project organization:** its name and owners, created when the app is registered (not by this ADR).
3. **Client ID delivery:** a build define or checked-in non-secret configuration.

## Consequences

- No client secret, backend, or token broker exists.
- No callback or redirect design is needed on either platform; D-05 resolves to "none needed" if this is accepted.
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
