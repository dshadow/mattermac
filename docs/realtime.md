# Phase 4: real-time infrastructure

The app owns one `RealtimeSession` across all windows. Authentication starts it
only after verifying the saved or newly issued account. Logout, authentication
expiry and application termination cancel its tasks and close its socket.
Expiry clears disposable in-memory messages while preserving the Keychain record
for same-account reauthentication. Phase 5 adds account-scoped persistence;
see [persistence.md](persistence.md) for current cache, draft and cleanup behavior.

## Transport and authentication

`URLSessionWebSocketTransport` connects to `/api/v4/websocket`, preserving the
configured deployment subpath. HTTPS becomes WSS. Normal launches require HTTPS
and system certificate trust. Explicit Debug local test mode permits loopback
HTTP/WS; see [local-testing.md](local-testing.md). Redirects, cookie storage, URL caches and
credential storage are disabled. Frames are limited to 1 MiB. Socket errors never
include raw server messages, URLs, account identifiers, tokens or message bodies.

The app uses bearer-header authentication, already verified during discovery.
The core also supports an explicit `authentication_challenge` mode: client
sequence 1, JSON token payload, matching `seq_reply: 1` with `status: OK`, plus
the authenticated `hello`. Events arriving between hello and challenge reply are
bounded and processed as recovery events. Tokens never enter URLs or logs.

Every fresh socket starts server sequence tracking at zero. Action replies have
an independent client sequence and do not advance server sequence. Duplicate
events are ignored; a forward gap, malformed supported event or unexpected hello
forces a fresh connection and authoritative recovery. Unknown/plugin event
payloads are discarded while their envelope sequence still advances.

The reader stays active while REST recovery and heartbeats run. Ping runs every
20 seconds with a 10-second deadline; hello/authentication has a 15-second
deadline. A deadline closes the socket before awaiting child cancellation, so a
suspended receive cannot prevent reconnect. Reconnect uses exponential equal
jitter: 0.5–1 second initially, bounded at 15–30 seconds. Backoff resets after
60 seconds of stability. REST identity verification before every dial catches
expired tokens even when close frames omit the reason. A 401 enters the existing
same-account reauthentication flow; transient failures preserve the session.

`RealtimeLifecycle` bridges app-wide AppKit sleep/wake and `NWPathMonitor` updates.
Sleep/offline cancels the connection; wake, reachability and route/interface
changes restart and recover it. Monitoring is independent of scene activation
and window count. Changing channels closes the old connection and recovers the
new window, keeping one reader and one owner throughout.

## Synchronization rules

`SynchronizationCoordinator` is the only writer of visible messaging snapshots.
Both REST imports and WebSocket post/reaction events pass through the session's
Core Data repository before visible publication. The coordinator keeps a bounded
value snapshot; background transactions preserve these synchronization rules.

- Memberships are fetched again after every connection, including server restart.
  Team results are deduplicated by channel ID. Channel/member/team events trigger
  authoritative membership recovery; removal of the selected channel clears its
  window and chooses an accessible channel.
- The selected window contains at most 200 posts. Initial load, channel changes,
  reconnect and wake fetch a complete latest-200 snapshot. Replacing the window
  recovers missed creations, edits and deletions without a resumable server cursor.
  Older history and inactive channels are fetched when selected; this phase does
  not promise a full offline history or recovery beyond that window.
- For the discovered Mattermost 11.7/11.9 contract, `update_at` orders post
  revisions; larger values win, with the existing socket value winning ties.
  `delete_at > 0` and `post_deleted` remove posts. Session-window tombstones prevent
  delayed REST responses or replayed events from resurrecting deleted posts.
  Events received during an import overlay its historical snapshot.
- Tombstones survive reconnect for the selected window. Channel/account reset
  invalidates all import tickets before retiring markers and rebuilding the
  complete window. At the 2,000-mutation/tombstone limit, recovery discards the
  disposable window and starts a new fenced snapshot rather than growing memory.
- Posts flagged `has_reactions` receive authoritative reaction-list reads, with
  at most four concurrent requests. Mattermost omits this flag when false. A
  baseline and socket deltas are merged in the same synchronous commit; socket
  changes during the import win. Recovery clears missed reaction removals.
- Each import ticket carries account/window generations and a mutation boundary.
  Posts, reactions and the completed-import checkpoint publish together, without
  suspension. A failed import never advances the checkpoint. The checkpoint is
  a local completed-snapshot marker, not a server replay sequence. Phase 5 saves
  imported data/latest-window/checkpoint atomically before publication. Restart
  displays verified account cache, then performs full recent-window recovery.
- Every network run also carries a generation fence. Delayed REST results, socket
  callbacks and unauthorized callbacks from an earlier logout, renewal, channel
  selection or connection restart cannot mutate the replacement session.

Status changes, typing, reaction changes and notification-related invalidations
are routed separately from post rendering. Typing has an eight-second TTL,
swept every five seconds;
presence/typing clear during recovery. Reaction identity is post/user/emoji, so
duplicate additions and removals are idempotent. Live mention candidates exclude
self-posts and use bounded post-ID deduplication. Historical imports and recovery
never create notification candidates or mark channels read. Native desktop
notifications, user/profile views and durable unread reconciliation remain in
their feature phases; `notificationRevision` is an invalidation signal for them.

## Data handling

Messages and reaction identities are processed only to display the user's
configured Mattermost account. No analytics or third-party service is introduced.
User-directed server access is the existing processing purpose; the deployment
operator remains responsible for its applicable legal basis. Values stay in
memory until window/account reset or process exit. Statuses are limited to 256
users, typing to 100 users, mention candidates to 100 IDs, notification dedup to
2,000 IDs, reaction snapshots/deltas to 2,000 entries and memberships to 10,000
unique channels. Exceeding synchronization limits forces recovery. HTTP logging
continues to contain only fixed operation names, attempt numbers and status codes.
No production messages or credentials are used by automated tests.

## Validation

Package tests exercise header/challenge authentication, interleaved handshake
events, sequence duplicates/gaps, bounded jitter, live create/edit/delete,
authoritative post/reaction recovery, REST/socket races, tombstones, historical
notification suppression, unknown events, stale generations, sleep/network
transitions, expiry and shutdown. Native loopback tests exercise an actual HTTP
101 upgrade, masked client frames, ping/pong, receive cancellation and rejected
cross-host redirects through URLSession.

Live two-client acceptance remains a manual check against the local Compose
server using Debug local test mode, or a trusted HTTPS test server. Use synthetic
content in an accessible channel:

1. Sign in with Mattermac and the official client; choose the same channel.
2. Create, edit and delete a post in the official client; verify live changes.
3. Add/remove reactions; verify the native read-only reaction labels.
4. Disconnect the network, mutate posts/reactions, then reconnect. Verify the
   latest-200 window matches the official client with unique post IDs.
5. Repeat after sleep/wake and local server restart. Check the recovery status.
6. Revoke the test session, then verify same-account reauthentication; sign out
   and verify all message state disappears in every native window.

## Phase 18 reliability

Connection status distinguishes DNS, offline/timeout, TLS verification, server availability,
permissions, rate limits and unreadable responses using fixed local text. HTTP error bodies,
underlying NSError descriptions, request URLs and credentials never enter these messages.
URLSession keeps its default certificate checks; no trust override or certificate bypass exists.
DNS and transient socket failures reconnect through bounded jittered backoff. Read requests
have a bounded retry budget; mutations are never automatically repeated.

The realtime loop retains Retry-After guidance after HTTP retries exhaust their budget.
Manual Retry, route changes and sleep/wake cannot shorten that deadline. The wait remains
cancellable on stop/logout. After a successful authoritative recovery, connection errors clear.
Long waits use cancellable chunks of at most one day. Rate limits from independent user-started
operations remain visible errors and require a deliberate retry.

HTTP 401 and deactivated current-user responses expire the session while preserving outgoing
content. HTTP 403 and membership/channel deletion events cancel concurrent imports, purge
disposable permission-sensitive content and recover memberships. Missing/deleted authors retain
readable fallback labels; deactivated profiles show “Deactivated user.” Profile-update events
invalidate resident authors/avatars so stale names do not remain indefinitely.

Sequence duplicates are ignored; gaps trigger authoritative recovery. Persisted post revisions
and tombstones prevent stale events/imports from undoing newer changes or reviving deletions.
Malformed payloads produce typed errors and reconnect without publishing partial state.
Post pages reject dictionary keys that differ from their post IDs and repeated ordering IDs,
preventing malformed successes from reaching unique-key dictionary or UI construction.
Stop/logout cancels an in-flight message submission itself; its durable sending record remains
available for correlation-based reconciliation after restart. Network cancellation cannot prove
whether the server accepted a mutation. Unconfirmed sends always require a delivery check or
explicit duplicate-risk acknowledgment before retrying.

Automated tests cover these paths with synthetic transports and SQLite stores. Real certificate
fixture checks, server restarts, membership revocation and hardware sleep/wake remain manual
acceptance alongside the two-client procedure above. Destructive migration/import/send process
termination and physical disk-full checks are described in `persistence.md`.

## Protocol references

- [Mattermost WebSocket endpoint and authentication](https://docs.mattermost.com/api/reference/connect-web-socket).
- [Mattermost 11.7.11 event envelope and event names](https://github.com/mattermost/mattermost/blob/v11.7.11/server/public/model/websocket_message.go).
- [Mattermost 11.7.11 reference WebSocket client](https://github.com/mattermost/mattermost/blob/v11.7.11/server/public/model/websocket_client.go).
- [Mattermost 11.7.11 post revision and reaction flag fields](https://github.com/mattermost/mattermost/blob/v11.7.11/server/public/model/post.go).
