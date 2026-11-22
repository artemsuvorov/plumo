# ADR-017: GitHub authentication and repository provisioning (proposed M7 design)

- Status: **Proposed** (2026-11-22). This is a proposed design for M7, not an implementation commitment. Nothing here is implemented, no GitHub App is registered, and no dependency is added. The owner accepts, changes, or rejects it before M7 starts.
- Date: 2026-11-22
- Addresses: D-04 (GitHub auth model) and D-05 (callback strategy) in `docs/12-open-decisions.md`; the M7 default between one remote per vault and a branch per vault (ADR-015, section 5).
- Related: ADR-003 (Git first), ADR-015 (sync layout), ADR-016 (data root; credentials never there), ADR-014 (Git backend, to come), `docs/06-sync-git-auth.md`, slice 4 of `docs/spikes/M5-git-backend.md`.
- Sources: official GitHub documentation, read on 2026-11-22 (listed at the end). GitHub changes these pages; re-check them when M7 starts.

## Context

The owner's intended experience (2026-11-22):

1. The user connects GitHub through browser authorization using the **GitHub App device flow**, without creating a personal access token by hand.
2. Plumo stores and refreshes the credentials securely.
3. The user picks an existing repository, or Plumo creates a private one through the GitHub API.
4. Plumo configures the remote and handles Git authentication without the user seeing it.

Evidence already gathered in the M5 spike (slice 4):

- GitHub makes the first branch pushed into an empty repository its default branch, and then refuses to delete it.
- A token without the Contents permission is refused with HTTP 403 on clone; the REST API's `X-Accepted-GitHub-Permissions` header says what is missing (`contents=read`).
- git_dart sends credentials with every request; git2dart only when the server challenges.
- Plumo's Android release manifest has no INTERNET permission yet (M6 adds it).

Slice 4 used a fine-grained personal access token, not a GitHub App user access token.

## What GitHub documents (verified 2026-11-22)

### Device flow for GitHub Apps [1]

- **The app setting must be on.** "Before you can use the device flow, you must first enable it in your app's settings." This is the **Enable Device Flow** checkbox on the app registration [7]. Without it the token endpoint returns `device_flow_disabled`.
- **Step 1:** `POST https://github.com/login/device/code` with `client_id`. The response has `device_code`, `user_code` (8 characters with a hyphen), `verification_uri` (`https://github.com/login/device`), `expires_in` (default 900 seconds), and `interval` (default 5 seconds).
- **Step 2, what the user sees:** Plumo shows the `user_code` and opens `verification_uri` in the system browser. The user signs in to GitHub if needed, enters the code, and approves the app. The consent page names the app and what it asks for: verify the user's identity, know which resources the user can access, and act on the user's behalf [8]. If the code is not entered within `expires_in`, it is invalid and the flow starts again.
- **Step 3:** poll `POST https://github.com/login/oauth/access_token` with `client_id`, `device_code`, and `grant_type=urn:ietf:params:oauth:grant-type:device_code`, never faster than `interval`.
- **Errors while polling:** `authorization_pending` (keep polling); `slow_down` ("5 extra seconds are added to the minimum interval", and the response carries the new `interval`, which Plumo must use from then on); `expired_token` (the page also calls it `token_expired`; request a new device code); `access_denied` (the user cancelled); `incorrect_device_code`; `incorrect_client_credentials`; `unsupported_grant_type`; `device_flow_disabled`; `unverified_user_email`. Plumo should treat unknown error codes as a failed attempt with a retry offer, not a crash.
- **No client secret.** The device-flow requests take only the client ID.

### User access tokens versus OAuth App tokens [1] [2] [3] [9]

- A GitHub App user access token (`ghu_` prefix) has **no scopes**. It "only has permissions that both the user and the app have", and it reaches only resources both can access. The `scope` parameter's only supported value is `offline_access`.
- With token expiration on (the default, and GitHub "strongly recommends" leaving **Expire user authorization tokens** selected [7]), the token response includes `expires_in` = 28800 (**8 hours**), a `refresh_token` (`ghr_` prefix), and `refresh_token_expires_in` = 15897600 (**6 months**).
- **Refresh:** `POST https://github.com/login/oauth/access_token` with `client_id`, `grant_type=refresh_token`, and `refresh_token`. `client_secret` is "**Required** unless the user access token was generated using the device flow" [2].
- **Rotation:** "Once you use a refresh token, that refresh token and the old user access token will no longer work" [2]. Every refresh returns a new pair; the old pair dies at once.
- If the refresh token expires or is rejected (`bad_refresh_token`), the user runs the device flow again.
- OAuth App tokens, by contrast, are limited by scopes and are long-lived by default; creating a private repository through an OAuth App needs the broad `repo` scope, which reaches every repository the user can access [3] [4].
- **Revocation:** the user can revoke the app under GitHub Settings, Applications, Authorized GitHub Apps; "any tokens associated with the authorization will be revoked as well" [9] [10]. The API endpoints `DELETE /applications/{client_id}/token` and `DELETE /applications/{client_id}/grant` need Basic authentication with the **client secret** [11], so a client without a secret cannot call them. A token pushed to a public repository or gist is revoked automatically [9].

### Public clients [5]

GitHub's best-practices page says a native app "cannot secure your client secret". The device flow and refreshing device-flow tokens both work with the client ID alone, so **Plumo needs no client secret anywhere**: not in the binary, not in the repository, not on a server. The client ID is public and is not a secret. Anyone can reuse it to start a device flow that shows Plumo's name, so the client ID proves nothing about the caller; Plumo must not build any trust on it.

The same page advises: "do not enable the device flow for your application unless you are using the app in a constrained environment (CLIs, IoT devices, or headless systems)", and prefers authorization code with PKCE, because a device flow needs no redirect URI and an attacker can start one in the app's name for phishing [5]. The token-generation page, in contrast, says desktop applications "should use the device flow" [1]. The pages disagree. This proposal follows the owner's choice of device flow, because it avoids a client secret entirely and the callback problems of D-05 on both platforms. The phishing risk falls on users who are sent a code by someone else; Plumo mitigates what it can (see Security). If the owner prefers GitHub's PKCE advice instead, note that GitHub's web flow requires `client_secret` at the token exchange even with PKCE [1], so the secret would ship in the binary [5]; that is a weaker position than the device flow, not a stronger one.

### Permissions [6]

The GitHub App's repository permissions, as least privilege for Plumo:

| Permission | Access | Why |
| --- | --- | --- |
| Contents | read and write | Git clone, fetch, and push over HTTPS. Slice 4 showed a token without it is refused with 403. |
| Metadata | read | `GET /user/repos`, `GET /user/installations/{id}/repositories`, repository lookups. |
| Administration | write | `PATCH /repos/{owner}/{repo}` with `default_branch` (Administration write, user and installation tokens). One of the permissions listed for `POST /user/repos`. |
| Repository creation | write | Also listed for `POST /user/repos`. |

No account permissions, no organization permissions, and no webhooks are needed. (GitHub sends a `github_app_authorization` webhook when a user revokes [1]; Plumo runs no webhook receiver and needs none.)

**Repository creation (to validate).** `POST /user/repos` creates a repository for the authenticated user; `private: true` makes it private, and `auto_init` creates an initial commit with a README [4]. GitHub's permissions table lists it under both **Administration** (write) and **Repository creation** (write), each with the "additional permissions" mark, which means either several permissions are required or any one of a set suffices [6]. The endpoint's own page names only classic scopes [4]. The M7 spike must establish which of the two the endpoint actually requires for a user access token, and read `X-Accepted-GitHub-Permissions` on a refusal. Administration write is broad (it also allows renaming, archiving, and changing visibility); if Repository creation alone suffices for creation, Administration may still be needed only for setting the default branch, which `auto_init` or a deliberate first push could make unnecessary.

### Installation scopes the user token [1] [12] [13]

- Authorization and installation are separate: a user can authorize an app without installing it, and the reverse [8].
- "The app can only access resources in an account where it is installed" [12], and only those the user can access too. A user who authorized Plumo but did not install it, or installed it on **Only select repositories** that exclude a repository, gets no access to that repository through Plumo, even if the user owns it.
- The installer chooses **All repositories** or **Only select repositories** [13]. "If the app creates any repositories, the app will automatically be granted access to those repositories as well" [13]. Whether that covers a repository created with a user access token under "Only select repositories" is not stated; M7 must test it.
- `GET /user/installations` lists the app's installations the user can access, and `GET /user/installations/{installation_id}/repositories` lists the repositories the token reaches within one [1] [14]. This is the repository picker's data source; `GET /user/repos` would also list repositories the token cannot use.
- A **private** GitHub App "can only be installed on the account that owns the app" [15]. For personal use this is enough; distributing Plumo to other users needs a **public** app (anyone can then install it; it is not listed in the Marketplace unless published there).

### Git over HTTPS with the user token

GitHub documents the HTTPS convention `https://x-access-token:TOKEN@github.com/owner/repo.git` for **installation** tokens [16], and the general rule that Git over HTTPS takes a token where it would prompt for a password [17]. No page read states it for GitHub App **user** access tokens. It is expected to work, but **it is not validated**: the first M7 spike step clones and pushes with a `ghu_` token. Plumo passes the token only through the backend's credential callback (git2dart) or per-request header (git_dart), with `x-access-token` as user name and the token as password, never in the remote URL.

**Expiry during long operations.** A Git operation authenticates per HTTP request. A token can expire between requests of one operation (a large first clone, or a git_dart operation that sends credentials on each request). Plumo:

1. refreshes before starting a network operation if the token expires within a margin (proposal: 30 minutes, well under 8 hours);
2. on 401 during an operation, refreshes once and retries the operation from its start (fetch and push are restartable; ADR-006 and M6 already require a sync to be safely repeatable);
3. never runs two refreshes at once: refresh rotation invalidates the old refresh token, so concurrent refreshes would sign the user out. One `GitHubCredentialProvider` per account serializes refreshes and persists the new pair to secure storage **before** handing out the new access token. If the app dies between GitHub issuing a pair and storing it, the old refresh token is already dead and the user must reconnect; this window is small and must be visible as "Reconnect GitHub", not a silent failure.

### Detecting missing permissions [6] [18]

On "Resource not accessible by integration" (403), `X-Accepted-GitHub-Permissions` lists the required permissions, for example `contents=read`; alternatives are separated by `;`. Plumo maps the common cases to user-facing states:

- Repository not in the installation: "Plumo cannot see this repository. Add it to the Plumo app's repository access on GitHub." with a link to the installation settings.
- App installed without a needed permission (for example after the app's requested permissions change, which the installer is expected to approve; to confirm in M7): "Approve Plumo's updated permissions on GitHub."
- 401: refresh once, then "Reconnect GitHub".

Git transport failures (403 on clone or push) carry no such header; after a Git 403, the provider adapter checks the repository with the REST API to say which case applies, as slice 4 did by hand.

## Proposed design

### User journey

1. **Connect GitHub.** Plumo requests a device code, shows the code large, copyable, with "Open GitHub" (system browser; never an embedded web view), a countdown to `expires_in`, and Cancel. It polls in the background, honoring `interval` and `slow_down`. The connected account is shown by login name from `GET /user`.
2. **Install check.** If `GET /user/installations` returns no installation on the user's account, Plumo explains that GitHub asks for repository access separately and opens the app's installation page; "Only select repositories" is recommended and explained.
3. **Choose or create.** The picker lists repositories from the installations. "Create a private repository" proposes a name and calls `POST /user/repos` with `private: true`. If the new repository is not visible in the installation afterwards, Plumo says so with the install-settings link rather than failing at first sync.
4. **Default branch.** For a new repository Plumo sets the default branch deliberately before the first vault branch is pushed: either `auto_init` (GitHub's default branch with a README) or a first push of a small branch holding no vault, then `PATCH` `default_branch` only if needed. Which is used depends on the remote-layout default below and on the Administration finding.
5. **Sync.** The remote URL `https://github.com/<owner>/<repo>.git` (no credentials in it) is written by the sync subsystem into its binding (ADR-015, in the data root). Credentials are supplied at each operation by callback.
6. **Sign out.** Plumo deletes the tokens from secure storage, forgets the account binding, and keeps all vaults and local Git data (sync becomes "Not connected"). Because a public client cannot call the revoke API, Plumo then offers "Also revoke Plumo's access on GitHub", opening the Authorized GitHub Apps settings page. The UI must not claim the token is revoked when it was only deleted locally.

### Layering (behind the sync-provider abstraction)

```text
UI (Connect, picker, status)  -> SyncAccountController (view model)
  -> SyncProvider port: connect / listRemotes / createRemote / credentialsFor(remote) / disconnect
     -> GitHubProvider (adapter): device flow, REST calls, permission diagnosis
        -> CredentialStore port -> platform secure-storage adapter
  -> Git transport (ADR-014 backend): receives a CredentialCallback(remoteUrl) -> (user, secret)
```

- Everything GitHub-specific (endpoints, client ID, token format, installations, error mapping) lives in the GitHub provider adapter.
- The Git transport sees only a callback that returns a user name and secret for a URL, and a failure type for "authentication rejected". It knows nothing about refresh or GitHub.
- Vault, merge engine, index, and data-root code know nothing about accounts. A plain Git remote with a user-provided credential (any host) remains a supported provider; repository creation is optional in the port.
- The client ID is build configuration supplied through the composition root (`--dart-define` or a checked-in non-secret config chosen in M7), not a constant in domain code. It is not a secret, but keeping it configurable lets a fork or test build use its own app.

### Credential storage

- Tokens are stored only in platform secure storage: on Windows, Credential Manager (DPAPI-protected, per user and machine); on Android, Keystore-backed encryption of an app-private entry. The plugin is chosen in M7 after the usual license and maintenance check (`flutter_secure_storage` is the obvious candidate); no dependency is added by this ADR.
- Never in the vault, `.plumo/`, the app data root (ADR-016), Git config, remote URLs, the registry, preferences, logs, crash reports, or exceptions. The data root's sync area may hold a non-secret account reference (provider, login, account ID) so a binding can find its credential.
- One stored credential set per device and GitHub account: the access token, its expiry, the refresh token, and its expiry. Each device connects on its own (credentials do not travel, ADR-016); revoking one device's tokens is only possible by revoking the whole authorization on GitHub, which signs out every device. This limitation is shown in the sign-out text.

### Security considerations

- **No client secret** exists for Plumo; device flow and device-flow refresh need none.
- **Least privilege:** Contents write, Metadata read, and only the creation and administration permissions proven necessary; recommend "Only select repositories". Document the requested permissions in the app's description and in Plumo's connect screen.
- **Redaction:** a single redaction helper used by logging and error formatting replaces anything matching `gh[oupsr]_[A-Za-z0-9_]+` and any `Authorization` header value; tests assert that failure messages from both Git backends and the REST client contain no token.
- **Device-flow phishing:** Plumo only ever shows codes it requested itself, tells the user to enter the code only into `github.com/login/device`, and never accepts a code from outside. The owner should know that someone else can show a Plumo-branded consent page with their own code.
- **Token leak:** an 8-hour access token limits exposure; a leaked refresh token gives up to 6 months until used once by the legitimate client (rotation then kills the attacker's copy, or the attacker's use kills Plumo's, which shows as "Reconnect GitHub" and should prompt the user to revoke on GitHub). The response to a suspected leak is revoking the authorization in GitHub settings, then reconnecting. A token in a public repository is revoked by GitHub automatically [9].
- **Shared access boundary (ADR-015, section 5):** with a branch per vault, every vault in one remote is reachable by any token that can reach the repository, and the installation grants Contents write repository-wide. Branch protection does not separate vaults for the same user.

## Open decisions (for the owner, before or during M7)

1. **Device flow versus GitHub's PKCE advice.** This proposal keeps device flow (no secret at all). Confirm, knowing GitHub's best-practices page discourages it for apps that are not constrained [5].
2. **Remote layout default** (ADR-015): proposal is **one private repository per vault** by default, because the installation grants Contents write per repository and a separate repository is the only real access boundary on GitHub; branch per vault stays an option for users who choose it, with the shared boundary explained. For one remote, how a new device lists vault names without fetching every branch stays open.
3. **Repository creation permission:** Repository creation write alone, or Administration write as well. Settle by the M7 spike; prefer the narrower.
4. **Private versus public GitHub App registration:** private suffices while only the owner uses Plumo; public is needed before anyone else can install it. Who owns the registration (personal account or an organization) is the owner's choice.
5. **Default branch strategy** for new repositories: `auto_init` or a deliberate first push (depends on 2 and 3).
6. **Client ID delivery:** build define versus checked-in configuration.

## To validate in the M7 spike (both platforms, release builds)

- Clone, fetch, and push with a `ghu_` user access token through git2dart and git_dart, user name `x-access-token`.
- `POST /user/repos` with a user access token: required permissions, and whether a new repository joins an "Only select repositories" installation.
- Refresh rotation, a deliberately expired access token mid-operation, and a revoked authorization (expected 401 "Bad credentials").
- `X-Accepted-GitHub-Permissions` on a user-token 403.
- The Windows and Android secure-storage adapters survive app restart and update; on Android, behavior after the Keystore key is lost (app data cleared, backup disabled by ADR-007) is "Reconnect", never a crash.
- The Android INTERNET permission in the release manifest (M6 prerequisite).

## Consequences

- No callback or redirect design is needed on either platform (D-05 resolves to "none" if this is accepted).
- No backend or token broker is needed.
- The user performs two GitHub steps the first time (authorize, then install with repository access); the UI must explain why.
- Sign-out cannot revoke tokens server-side; Plumo hands the user to GitHub's settings for that.

## Sources

Official GitHub documentation, read 2026-11-22:

1. Generating a user access token for a GitHub App — https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app
2. Refreshing user access tokens — https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens
3. Differences between GitHub Apps and OAuth apps — https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/differences-between-github-apps-and-oauth-apps
4. REST API endpoints for repositories (Create a repository for the authenticated user; Update a repository) — https://docs.github.com/en/rest/repos/repos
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
16. Authenticating as a GitHub App installation — https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/authenticating-as-a-github-app-installation
17. About remote repositories — https://docs.github.com/en/get-started/git-basics/about-remote-repositories
18. Troubleshooting the REST API — https://docs.github.com/en/rest/using-the-rest-api/troubleshooting-the-rest-api
