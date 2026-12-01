# Authentication lifecycle (Phase 3)

`AuthenticationSession` is a single app-owned observable model shared across
windows. Native login accepts an HTTPS base URL, username/email, password and an
optional MFA code. LDAP verification belongs to Mattermost. The existing API
client sends `POST /api/v4/users/login` once and extracts the response `Token`
header. Errors use fixed messages; no server error body is displayed or logged.
Passwords and MFA codes are cleared from the form on submission and disappearance.
SSO browser authentication is outside this phase.

`KeychainSessionStore` stores one active session record: server address, opaque
user ID and token. This record lives only in the file-based macOS Keychain, using
the stable local signer described in [signing.md](signing.md). It is neither
synchronizable nor stored in preferences, Core Data, files or logs. The Keychain
query disallows authentication UI; a locked/inaccessible item produces a visible
retryable error. No password, MFA seed or MFA code is persisted. User identity is
read from the server and held in memory only while authenticated.

Startup loads the credential and verifies `/api/v4/users/me`, including an exact
user ID check, before exposing authenticated content. Offline, trust, decoding
and other verification failures keep the saved credential and show Retry/Sign
Out. HTTP 401 pauses account work and shows reauthentication. Returning to an
active window and a 60-second active-window timer check the session; the menu
also exposes Check Session. Normal launches require HTTPS and system TLS trust;
redirects are rejected. Explicit Debug local test mode permits loopback HTTP
through the whole session lifecycle and uses a separate Keychain service. See
[local-testing.md](local-testing.md) for setup and real-server acceptance.

All future authenticated REST consumers must call `AuthenticationSession.perform`
and scope displayed state by `SessionAccount` (server address and user ID). A
generation check rejects results from a previous session, including responses
arriving after logout or expiry. Every 401 locks the session and pauses sends.
Authentication attempts are serialized across all windows. Reauthentication
requires the original server and user ID; an issued session for a different user
is revoked rather than replacing the saved account.

`AccountSessionData` is the integration contract for the persistence/send phases:

- `pause` stops sends while retaining durable drafts and uncertain pending sends.
- `reconcile` must resolve uncertain outcomes for the same account before any
  sends resume; failure leaves authentication locked.
- `hasUnsentContent` requires confirmation before destructive logout. Cancel
  leaves the session and content intact.
- `clear` deletes account-owned cache, drafts, pending sends and additional
  account Keychain items, retaining files exported to user-selected locations.

Phase 5 supplies `AccountPersistence` as the production implementation, with
account-scoped cache and independent durable outgoing records. Pause preserves
unsent work; confirmed cleanup closes stores and removes app-owned files and
sidecars. No pending message is replayed during activation. Composer/sending
must resolve submitting/uncertain outcomes before enabling network retries.
See [persistence.md](persistence.md) for migration/recovery and retention policies.

Logout immediately invalidates the session generation and hides account content,
then attempts server logout without retries, clears account data and deletes the
Keychain record. Server failure still permits local logout, with a revocation
warning. Local cleanup failure keeps a locked cleanup screen; retry Sign Out to
finish, and do not allow account switching or restore in that state. A failed
Keychain save revokes the newly issued server token. Server-side expiry remains
authoritative; local credentials persist until logout or replacement by a renewed
session. Phase 5 adds only the account's messaging cache and durable unsent work;
no analytics or third-party service is introduced. Stored data supports the user's
requested connection and local messaging continuity on their chosen server.

Validation uses synthetic API fixtures and isolated synthetic Keychain records.
Live server sign-in and interactive MFA entry remain manual compatibility checks;
no production credentials or messages are used by the test suite.
