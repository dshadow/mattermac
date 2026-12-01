# Security review (Phase 19)

Reviewed 2026-11-01 against the Phase 19 checklist and production-readiness
acceptance criteria. Evidence uses the current source tree, existing phase docs,
and automated `SecurityReviewTests` plus earlier auth/attachment/formatting tests.
No production credentials or live production writes were used.

## Verdict

Acceptance criteria hold:

- Passwords and session tokens do not appear in application logs, UserDefaults
  preferences, or Core Data / outgoing-store models.
- Session credentials live in the macOS Keychain via `KeychainSessionStore`.
- HTTP, WebSocket and attachment transports keep platform certificate validation
  and reject redirects; Release builds require HTTPS.

Residual risks below are documented limits, not silent bypasses.

## Checklist

### Credentials and Keychain

- Login sends password and optional MFA once through `POST /api/v4/users/login`.
  Neither secret is persisted. The login form clears password/MFA on submit and
  disappearance.
- `KeychainSessionStore` stores one active record: server address, opaque user ID
  and session token. Service is `io.github.dshadow.mattermac.session` (or
  `.local-test-session` / `.session-probe`). Items are non-synchronizable and use
  the file-based Keychain so local self-signed continuity remains possible; the
  data-protection Keychain is intentionally unused without a Team ID.
- Passwords, MFA seeds and MFA codes are never Keychain attributes. Credential
  and token types redact `description` / `debugDescription` / `Mirror`.
- Continuity across signed rebuilds is recorded in [signing.md](signing.md).

### Logs and API errors

- `APIRequestLogger` emits fixed operation names, attempt counts and HTTP status
  codes only. No URLs, headers, bodies, login IDs or tokens.
- Lifecycle logging records window appearance only.
- `APIError.recoveryMessage` and authentication UI messages use fixed local copy.
  Server error bodies are neither displayed nor logged.

### TLS and certificate trust

- Production path requires `https` / `wss`. System trust is unchanged; there is no
  custom trust store, pinning bypass or ATS exception in Release.
- Debug `Configurations/DebugInfo.plist` allows insecure HTTP only for
  `localhost`, `127.0.0.1` and `::1`, gated by explicit `allowInsecureLocalhost`
  for local Compose testing. Remote HTTP remains rejected.
- Certificate failures surface a fixed recovery string that never includes the
  underlying trust error text.

### Untrusted URLs and Markdown

- Shared renderer is native SwiftUI / Foundation Markdown. No WebView, HTML
  execution or remote Markdown image fetches.
- Opened links must be click-initiated `http`, `https` or `mailto` without
  embedded userinfo or control characters. `javascript:`, `data:`, `file:` and
  credentialed URLs are discarded.
- Custom emoji images load only from authenticated Mattermost endpoints after ID
  validation.
- Integration display overrides (`override_username`, `override_icon_url`) apply
  only to webhook and bot posts, which are labelled `BOT`. Override icons load only
  when they resolve to an `/api/v4/` path on the signed-in server (same scheme, host
  and port; no dot segments). Other icon URLs show a neutral icon instead of the
  poster's own avatar, unless the user lists the icon's domain in Settings ("Also load
  integration icons from", empty by default). Listed domains match exactly or as a
  parent of the icon host, HTTPS on port 443 only. Those requests carry no token or
  cookies, follow no redirects, use no disk cache, and accept PNG/GIF/JPEG/WebP up to
  256 KiB. The server's parent domain is suggested but never added automatically,
  because public suffixes such as `co.uk` cannot be detected without the Public
  Suffix List.

### File downloads and uploads

- Attachment transport is ephemeral URLSession: no shared cookies, credential
  storage, URL cache or redirects.
- Downloads stream to account-scoped scratch files with declared and actual size
  caps. Validation rejects Mach-O/PE/ELF/`#!` payloads, mismatched sizes and
  unsafe open types (`html`, `svg`, shell, etc.).
- Exports apply Launch Services quarantine metadata. Open uses an allowlist of
  passive image/PDF/text/media types. Validation is not a malware scan.
- App-owned directories use mode `0700`; store and attachment files use `0600`.

### Local cache privacy

- Account data lives under Application Support
  `Mattermac/Accounts/<SHA256(server + NUL + user)>/`. Identifiers are never path
  components.
- Core Data models have no password, MFA or session-token attributes. Credentials
  stay in Keychain and process memory.
- UserDefaults holds only non-secret UI/settings values (for example cache
  retention days, send-key preference, team-label toggle, account-keyed favorite
  channel IDs). Opaque favorite channel IDs may remain after logout; they are not
  credentials.
- FileVault is user-controlled. The app does not provide independent database
  encryption, does not manage external-storage/backup features, and does not
  delete user-exported files on logout. See [persistence.md](persistence.md) and
  [environment.md](environment.md).

### Logout and session expiration

- Sign Out always asks for confirmation; unsent drafts or pending messages need an explicit
  discard. Confirmed logout advances the session generation, stops realtime work, attempts
  server logout without retries, clears account-owned stores/attachments and
  deletes the Keychain item. Cancel keeps the session.
- HTTP 401 pauses durable sends, preserves drafts and shows reauthentication for
  the same account. Cross-account sign-in is rejected. Failed Keychain saves
  revoke newly issued server tokens.

### Sandbox, entitlements and hardened runtime

- App target enables App Sandbox, hardened runtime, outbound network only, and
  user-selected file read/write for open/save panels. Camera, microphone,
  contacts, location, Bluetooth, USB, printing and incoming network remain off.
- No custom entitlements plist is checked in; Xcode generates sandbox entitlements
  from those build settings. Local signing identity and verification steps are in
  [signing.md](signing.md). Developer ID / notarization remain deferred.

### Dependencies

- No third-party Swift package dependencies. Runtime networking and storage use
  Apple frameworks only.
- Bundled static gemoji alias data (MIT) is not an executable dependency. Revisit
  vulnerability review when any runtime package is added.

## Organizational security requirements

Documented for this public client (see [environment.md](environment.md)):

| Topic | Requirement reflected in the app |
| --- | --- |
| Server choice | User-configured Mattermost URL; no hardcoded org endpoint |
| Transport | HTTPS with system certificate validation; no custom CA assumed |
| Authentication | Mattermost login with optional MFA; LDAP/SSO verification stays on the server |
| Local secrets | Session token in Keychain; passwords/MFA never stored |
| At-rest cache | User-controlled FileVault; no app-level DB encryption claim |
| Logout | Confirm before discarding unsent work; clear app-owned account data |
| Exports | User-downloaded files remain after logout |
| Distribution | Public MIT source; local development signing; notarized binaries deferred |
| Telemetry | No analytics or third-party telemetry services |

Organization-specific SSO policy coverage beyond the tested password+MFA account
remains a deployment verification task, not an unresolved client secret-handling
gap.

## Validation

- New package tests: `SecurityReviewTests` (redaction, preferences, URL/server
  allowlists, download open policy, private file modes).
- Existing coverage retains auth body non-leakage, HTTP log metadata, redirect
  rejection, Markdown link filtering, attachment symlink/content checks and
  Keychain continuity probes.
- Full gate: `./script/check.sh` (formatting, package/hosted tests,
  Release build, whitespace).

## Residual / deferred

- Destructive disk-full and forced process-kill acceptance remains a production
  readiness gate from Phase 18.
- Real untrusted-certificate fixtures, official-client visual comparison and
  VoiceOver/permission UX remain manual.
- Account-keyed favorite channel IDs in UserDefaults may survive logout.
- When a paid Apple Developer account exists, re-verify Keychain access under
  Developer ID signing and notarization.
