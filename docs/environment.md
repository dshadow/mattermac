# Phase 0 — Environment discovery

Verified 2026-11-01 against the local Compose installation. Production evidence
includes earlier unauthenticated connectivity checks and the user's pasted
authenticated production probe report. Phase 1 and application implementation
have not started.

## Production connectivity

The supplied HTTPS target is deployed at the root path. Its hostname is not
duplicated here, to keep sensitive infrastructure details out of the repository.

| Check | Observed result |
| --- | --- |
| HTTPS root | HTTP 200, no redirects; normal certificate verification passes (`ssl_verify_result=0`) |
| REST v4 | `/api/v4/system/ping` returns `status: OK` |
| Version | Public client configuration reports `11.7.11`; custom organization build metadata present |
| WebSocket proxy | Earlier HTTP 101 upgrade; user-run authenticated WebSocket `hello` passed and reports version `11.7.11` |
| Authentication settings | Username/email login enabled; MFA enabled but not globally enforced; LDAP, SAML, Google, Office365 and OpenID flags disabled |
| Account authentication | Password + MFA API login passed; current user matches login, `auth_service=email/password`, `mfa_active=true` |
| Account access | 3 teams, 205 unique channel memberships: 58 public, 19 private, 115 direct, 13 group |
| Customization | Custom branding and plugins enabled; 4 active webapp plugins reported, identities and messaging impact unknown |
| Cleanup | Probe session revoked successfully; no messages posted |

The earlier unauthenticated WebSocket upgrade was held for five seconds, then
curl's explicit timeout closed it (exit 28). The subsequent user-run probe
establishes password + MFA login, current-user retrieval and authenticated
WebSocket hello, with verified HTTPS trust and rejected redirects. Credentials
and raw responses were not shared; only the sanitized report was supplied.
The probe created and revoked its own temporary session. Messaging operations,
reconnection and custom-build compatibility beyond these endpoints remain untested.
Global MFA enforcement is disabled, but the tested account has MFA active.

Connectivity succeeds from this development host. The user confirms that
Mattermost requires no VPN. The authenticated report lists 4 active webapp plugins.
User lacks permission to obtain their identities and suspects GitLab, Jira and
Calls/Jitsi; these names are unverified, not a confirmed inventory of all four.
Per user direction, plugin discovery and integration are deferred and do not block
Phase 0. Core Mattermost behavior is the current scope.

The user also states that TLS is not used. The supplied HTTPS endpoint does use
TLS, and certificate verification passed. For planning, interpret this as no
custom certificate setup or organization-specific TLS requirement, rather than
permission to disable HTTPS or certificate verification. If literal plain HTTP
was intended, the production endpoint/protocol needs clarification.
Production authenticated current-user/WebSocket checks passed in the user-run report.

## Verified local environment

| Item | Result |
| --- | --- |
| Deployment | Existing `compose.yaml`; both services running, Mattermost healthy |
| Base URL and path | `http://localhost:8065/`, root deployment; no subpath |
| Actual server version | Client configuration reports `11.9.1`; authenticated WebSocket hello reports the same version prefix |
| Compose images | `dotgrow/mattermost-team-edition-arm64:11.9.1`, `postgres:18.6-alpine` |
| REST API v4 | `GET /api/v4/system/ping` returns `status: OK` |
| Authentication | `POST /api/v4/users/login` accepts test credentials plus generated TOTP; `Token` response header present; MFA probe passed on 2026-11-01 |
| Current user | Authenticated `GET /api/v4/users/me` matches supplied login |
| Local authentication settings | Latest public configuration: username/email login and MFA enabled; MFA enforcement disabled; LDAP, SAML, Google, Office365 and OpenID login disabled |
| Test account MFA | TOTP enrollment complete; authenticated current-user response reports `mfa_active=true` |
| Account access | Latest run: 3 teams, 7 unique channel memberships (6 public, 1 direct); earlier sum of 9 counted repeated memberships across teams |
| WebSocket | `ws://localhost:8065/api/v4/websocket`, bearer header authentication, authenticated `hello` received |
| Reverse proxy | None specified in Compose; direct published port verified. Production authenticated WebSocket hello separately verified |
| Plugins/customization | Latest public configuration reports plugins disabled; authenticated `/api/v4/plugins/webapp` returns HTTP 501, which the probe treats as optional endpoint unavailability; custom branding disabled |
| TLS | Local test uses plain HTTP/WS on loopback; no local TLS endpoint configured or tested |
| VPN | No remote network path needed for loopback test; user confirms production requires no VPN |
| Probe toolchain | Apple Swift 6.4, arm64, macOS 27.0.1; strict Swift 6 concurrency, warnings treated as errors |

The current-user response omitted optional authentication/MFA fields. The probe
tolerates omission; omission alone is not proof that MFA is disabled. Public
configuration and successful login without an MFA code established behavior before
MFA enrollment. The updated probe generates a fresh TOTP code for password login;
authenticated checks now pass with MFA and report `mfa_active=true`.
The local server's `ServiceEnvironment` setting says `production`; that label
does not establish that this user-designated local development deployment is
the organization's production installation.

## Required daily workflows

User uses Mattermost around the clock. First-version workflow:
unread team → select team → unread channel → read thread/download attachments
→ reply → attach screenshots/documents.

Required features are team switching, accurate team/channel unread indicators,
thread reading/replies, attachment downloads, screenshot/document uploads,
message reactions, native mention notifications, and opening message links in
the default browser. Sustained daily use requires reliable synchronization and
recovery after disconnect/sleep/wake. Notifications while fully terminated are
not established; that limitation must be documented.

Message search is deferred because user does not use unreliable production
server search. User does not use plugins; plugin integration remains deferred.
DM/group-message usage and edit/delete needs were not separately confirmed.

## Compatibility assumptions and decisions

- Select **macOS 27.0 minimum, Apple Silicon only**, per user requirement.
  This supersedes the earlier proposed macOS 14.0 baseline.
- Public open-source GitHub distribution for the user, coworkers and other
  Mattermost users. Server URL is user-configured; organization infrastructure
  and credentials must not be embedded in public source.
- Use Apple's URLSession and URLSessionWebSocketTask. Discovery has no package
  dependencies, and no application project, storage, UI or reusable API layer.
- Preserve deployment subpaths when constructing REST and WebSocket URLs.
- Login uses JSON `login_id`/`password` and, for the enrolled test account, a fresh
  TOTP code in `token`; use the response-header session token
  for bearer authentication. LDAP, if production uses it, remains server-owned.
- Discovery endpoints passed against local 11.9.1 and production 11.7.11.
  Password + MFA login and authenticated WebSocket hello passed on both targets.
  SSO, messaging, history and reconnect remain untested. Check later operations
  against production 11.7.11 and its custom build.
- Production must use HTTPS/WSS with normal system certificate verification.
  No certificate trust bypass, custom CA installation or TLS exception was added.
- Test credentials are supplied locally through the environment variables below,
  never stored in source. The probe reads environment credentials and generates
  TOTP using Apple's CryptoKit; stdin remains available for password-only checks.
  Probe uses
  an ephemeral session, disables cookie/cache persistence and rejects redirects.
  It prints neither tokens nor response bodies, and logs out its own session
  on success or a failure after receiving a token.

## Safe testing procedure

Use the user-designated local Compose environment and supplied test account for
all further development and testing. User cannot create a production test account;
none is required for current scope. No further production testing is planned.
Do not import production data. This probe creates only a temporary login session;
it reads memberships and plugin metadata, opens a WebSocket, and revokes its
session. It never fetches message content, posts messages, changes memberships,
marks channels read, or modifies server settings. Exercise private channels,
DMs, group DMs and relevant roles using synthetic local fixtures as those features
are implemented. Local testing does not establish full production parity.

Compose now publishes database and Mattermost ports only on `127.0.0.1`.
Debug local test mode connects the native app without installing certificates;
see [local-testing.md](local-testing.md) for launch and live acceptance commands.
Existing Compose database credentials are development configuration supplied by
the user; the discovery work adds no credentials or tokens.

### Test credentials and MFA

The user has supplied these environment variables for the local test account:

| Variable | Purpose |
| --- | --- |
| `MATTERMOST_TEST_USERNAME` | Username for the login request's `login_id` |
| `MATTERMOST_TEST_PASSWORD` | Test account password |
| `MATTERMOST_TEST_EMAIL` | Alternative email login identifier |
| `MATTERMOST_TEST_TOTP_SECRET` | Base32 shared secret from MFA enrollment, not a six-digit code |

Export variables into the process running tests. Keep values outside source
control and documentation; do not print credentials or the TOTP secret in logs
or include them in command arguments. If using a local secrets file, ensure it
is ignored by Git before storing values.

Generate a fresh six-digit TOTP code immediately before each password login
using the enrolled secret, HMAC-SHA1, a 30-second time step, and the current Unix
time. Preserve leading zeros and keep the host clock synchronized. Send the code
as `token` in `POST /api/v4/users/login` alongside `login_id` and `password`.
Subsequent REST/WebSocket authentication uses the returned session token.

MFA setup is complete; the setup code is temporary and must not be reused.
Automated MFA login verification passed with a valid generated code. Missing,
incorrect, and expired-code server rejection checks remain pending. Offline
`--self-test` checks RFC 6238 SHA1 vectors, leading zeros, and Base32 validation.

### Run the probe

The probe reads exported test variables and generates a fresh MFA code immediately
before login. Username takes precedence over email; email is used if username is
absent or empty. Missing environment credentials fail without falling back to an
interactive prompt when any credential variable is present. An absent TOTP secret
permits password-only login; an empty or invalid secret fails before network access.
Keep account MFA enabled.

Build the minimal probe from the repository root:

```bash
mkdir -p tmp/phase0
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -warnings-as-errors -module-cache-path tmp/phase0/module-cache tools/EnvironmentProbe.swift -o tmp/phase0/environment-probe
```

With the test variables exported, run offline checks and the local MFA probe:

```bash
tmp/phase0/environment-probe --self-test
tmp/phase0/environment-probe http://localhost:8065
```

For a separate account without MFA, when no test credential variables are set,
username and password can still be supplied as two stdin lines. The password prompt
does not echo, and credentials do not appear in command arguments or shell history:

```bash
bash -c 'read -r -p "Login: " probe_login; read -r -s -p "Password: " probe_password; printf "\n"; printf "%s\n%s\n" "$probe_login" "$probe_password" | tmp/phase0/environment-probe http://localhost:8065; probe_status=$?; unset probe_login probe_password; exit "$probe_status"'
```

Local network access may require execution outside the agent sandbox. The first
login succeeded but decoding failed because optional user fields were omitted;
cleanup succeeded. After handling optional fields, the full probe passed, including
session logout. After adding MFA support, strict compilation, offline TOTP checks,
and the full local probe passed: MFA login, current user, 3 teams/9 channel memberships,
authenticated WebSocket hello, and session logout. The plugin endpoint returned
HTTP 501; discovery continues without plugin metadata. Generated executable and
module cache live only in `tmp/phase0/`.

### Production probe: paste-ready report

Historical discovery tool: its successful report is recorded above. User has now
selected local Mattermost for further testing; rerunning production is unnecessary
for current scope.

From the repository root, run:

```bash
bash tools/probe-production.sh
```

Requires macOS, Apple Swift toolchain (`swiftc`). The wrapper compiles
the standalone probe, runs offline checks, then prompts for the production HTTPS
base URL (including any deployment subpath), login, password, and a fresh six-digit
authenticator code. All inputs are hidden. Leave the code blank only for an account
without MFA. Do not disable MFA or share its enrollment secret to run discovery.
Use an authorized account with representative access; one login attempt is made,
with no automatic retries. A password-only API probe cannot verify browser SSO.

For an existing secret-manager environment, export these variables before running
the same command; no secrets need to appear in command arguments or history:

| Variable | Required / behavior |
| --- | --- |
| `MATTERMOST_PROD_URL` | Required HTTPS base URL; prompted if absent |
| `MATTERMOST_PROD_USERNAME` | Username or LDAP login ID; prompted if neither login variable is set |
| `MATTERMOST_PROD_EMAIL` | Alternative login; username takes precedence |
| `MATTERMOST_PROD_PASSWORD` | Required password; prompted if absent |
| `MATTERMOST_PROD_MFA_CODE` | Optional fresh six-digit code, leading zeros preserved |
| `MATTERMOST_PROD_TOTP_SECRET` | Optional Base32 secret instead of MFA_CODE; generates fresh TOTP before login |

Never set both MFA variables. Production mode ignores `MATTERMOST_TEST_*` and
does not load `.env`, preventing accidental use of local test credentials.
Environment values remain in the caller's shell until the caller unsets them;
the wrapper clears its own secret variables on exit. Interactive prompts avoid
storing secrets in the caller's shell. Do not run under shell tracing.

Output is shown in the terminal and saved with restricted permissions to
`tmp/phase0/production-report.txt`. Paste the block between
`BEGIN PHASE 0 PRODUCTION REPORT` and `END PHASE 0 PRODUCTION REPORT`, including
failures and cleanup warnings. The report omits hostname, deployment path, login,
password, MFA code/secret, session token, user/team/channel IDs and names, plugin
IDs, raw responses, and custom build metadata. It reports public configuration
flags, REST ping, account auth/MFA, aggregate channel-type counts, authenticated
WebSocket hello, and session cleanup. Optional public config/plugin metadata
failures do not prevent connection verification.

The probe uses system TLS verification, rejects redirects, preserves subpaths,
and keeps responses in ephemeral memory. It creates a temporary login session
and logs out that session on success or on failure after obtaining its token.
Abrupt termination or network failure can prevent cleanup; follow any printed
cleanup warning by revoking the probe session through Mattermost. Login and
WebSocket activity may appear in server audit/presence records. It does not fetch
posts, send messages, mark channels read, or change server/account settings.
Observed channel types indicate access, not whether that access represents every
required workflow. Webapp plugin counts do not inventory server-only plugins or
custom-build behavior. Optional missing account fields remain unknown.

Offline validation only (no production requests):

```bash
bash tools/probe-production.sh --self-test
```

## Confirmed distribution and local-data policy

User has supplied the remaining Phase 0 decisions:

| Requirement | Decision |
| --- | --- |
| Audience/distribution | Public open-source GitHub project for individual users, coworkers and other Mattermost users |
| Signing/license | No Apple Developer account; start with source/build instructions and local development signing. Developer ID/notarized binary releases deferred. MIT license selected and added in root `LICENSE` |
| Platform | macOS 27.0+, Apple Silicon only |
| FileVault | Each user controls FileVault; app does not enforce it or promise independent database encryption |
| External disks/backups | Features and policy deferred; no app-managed backup feature planned initially |
| Cache retention | User-configurable; default 30 days. Start with time since last access; clean expired app-owned cache automatically on startup and periodically while active |
| Disk cache quotas | Deferred; retention limits age, not total disk size. Bounded memory caches and pagination remain required |
| Drafts | Survive app restart and session expiry, excluded from disposable-cache eviction |
| Explicit logout | Confirm before discarding unsent drafts/pending work, then clear account credentials and app-owned local data. Cancel leaves account/data intact |
| User-downloaded files | Files saved to user-selected locations remain after logout; app-owned attachment cache is cleared |

No distributable app artifact exists yet. Developer ID certificates require Apple
Developer Program access, and Apple's normal notarization workflow requires
Developer ID signing. Source distribution and local builds can proceed while
that release capability is deferred. See [Apple Developer ID certificates](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)
and [notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

FileVault availability is not a guarantee that each user's local cache is protected;
documentation must describe this scope without claiming GDPR certification or
independent encrypted database files. Automatic cache cleanup is app behavior,
not removal from external/system backups or secure erasure of storage media.

## Remaining compatibility and implementation work

These are later validation tasks, not unresolved Phase 0 decisions:

| Area | Remaining work |
| --- | --- |
| Production compatibility | Root deployment, version 11.7.11, discovery REST endpoints and authenticated WebSocket verified; custom-build messaging compatibility remains untested |
| Organization authentication policy | Tested account uses email/password with MFA; policies for other accounts and SSO requirements remain unknown |
| Production connectivity | HTTPS trust and proxy upgrade verified; user confirms no VPN. No custom TLS setup assumed as explained above |
| Local test coverage | Existing local account accepted for current scope; add synthetic private/direct/group channel and role fixtures when relevant features are implemented. Production test account is not required |

Connection acceptance criteria pass for local and user-run production targets,
including password + MFA login, current user and authenticated WebSocket hello.
Phase 0 discovery and Phase 1 bootstrap are complete for the agreed scope.
Phase 2's initial HTTP slice is implemented below; full server compatibility,
public release signing and later feature validation remain future work.
No plugin integration or public publishing has been performed.

## Reusable HTTP client (Phase 2)

`Packages/MattermacCore` now provides `MattermostAPIClient` independently of the
graphical app. Its initial operations are login, logout, current user, joined teams,
joined channels for a team, bounded channel-post pages and post creation.
Phase 3's native login window uses these authentication operations, with Keychain
storage, startup verification, expiry handling and local account cleanup.

Example from an async caller, with credentials supplied by the caller:

```swift
let server = try MattermostServer(serverAddress)
let api = try MattermostAPIClient(server: server)
let credentials = try LoginCredentials(
  loginID: loginID, password: password, mfaCode: freshMFACode)
let session = try await api.login(credentials)
let teams = try await api.teams(token: session.token)
// Revoke this session when finished; also attempt cleanup after a later failure.
try await api.logout(token: session.token)
```

Use `MattermostServer("http://localhost:8065", allowInsecureLocalhost: true)` only
for the designated local environment. Other plain-HTTP hosts are rejected.
Deployment subpaths are preserved; supply the server base URL, without `/api/v4`.
URLs containing credentials, query strings, fragments or traversal segments are
rejected. Dynamic endpoint identifiers accept only ASCII letters and digits.

The default transport uses an ephemeral URLSession, rejects all redirects and
disables cookie, URL-cache and credential storage. System certificate validation
remains enabled. The default per-request timeout is 30 seconds, with a 60-second
resource timeout. The client is Sendable; each authenticated call receives its
own token, so the transport holds no mutable active-account token.

Channel history defaults to page 0 with 60 posts. `PostPage(number:size:)` accepts
nonnegative page numbers and sizes 1–200. Each call fetches one page; callers own
page retention and navigation. The joined-team and team-channel endpoints return
complete membership arrays and do not accept page arguments.

Only GET operations retry: three total attempts by default, with 0.5- and 1-second
backoff, for timeouts, connection loss/refusal and HTTP 408/429/500/502/503/504.
Retry-After seconds/HTTP dates and 429 X-Ratelimit-Reset relative seconds are honored.
Guidance longer than the configured delay budget (default 30 seconds) returns an
error with `retryAfter`, without retrying early. A caller making a later request
must honor that guidance too; cooldown state is not shared across calls. Offline,
authorization, trust and decoding failures are not retried. Login, logout and post
creation each make one attempt. A failed post response can still represent a
successful server write; reconcile before any user-initiated resend.

`APIError` carries safe categories, HTTP status and optional retry delay. It drops
remote error bodies/messages and underlying network descriptions, which can
contain private details. Cancellation propagates as `CancellationError` through
transport and retry waits. Debug HTTP logs contain fixed operation names, attempt
numbers and status/outcome only. No server/account IDs, URLs, bodies or credentials
are logged. Tokens and login credentials redact their debug/reflection output.
This layer retains response DTOs and credentials only in memory; it has no disk
store, analytics or extra dependencies.

`HTTPTransport` permits deterministic scripted tests. Package tests cover initial
endpoint contracts, MFA/header tokens, JSON decoding and timeline order, safe
errors, URL validation, bounded retries/server guidance, cancellation, and log
metadata. URLSession tests verify cookie/cache isolation and cancellation; a
synthetic loopback HTTP listener verifies redirects cannot forward credentials.
No production request or live Mattermost message write is part of these tests.

Contracts were checked against deployed production version 11.7.11's tagged
[user routes](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/user.go),
[team routes](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/team.go),
[channel routes](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/channel.go),
and [post routes](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/post.go).
Reset-header semantics follow the tagged
[rate limiter implementation](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/app/ratelimit.go),
which emits relative seconds rather than a Unix timestamp.
Existing discovery proves live login/current-user/membership compatibility for
11.7.11 and local 11.9.1. Post retrieval/creation currently have synthetic contract
coverage only; live messaging and custom-build parity remain unverified.
PUT/PATCH/DELETE, profile/membership details, edit/delete, threads, reactions and
read-state updates remain deferred to their feature milestones.

## Sources

- [Mattermost REST/WebSocket authentication contracts](https://docs.mattermost.com/api/reference/mattermost-api)
- [Mattermost MFA setup](https://docs.mattermost.com/administration-guide/onboard/multi-factor-authentication)
- [RFC 6238 TOTP algorithm and test vectors](https://www.rfc-editor.org/rfc/rfc6238)
- [Mattermost WebSocket endpoint](https://docs.mattermost.com/api/reference/connect-web-socket)
- Local Compose configuration and actual Swift probe results above.
- User-supplied sanitized production probe report, 2026-11-01.
