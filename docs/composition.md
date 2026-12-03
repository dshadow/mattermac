# Message composition

Phase 8 adds a native multiline NSTextView composer. Command+Return sends by default;
Return inserts a newline. Settings offer Command+Return or Return for sending.
Command+Return always sends. Marked IME text keeps its normal confirmation behavior. Standard
text selection, clipboard operations and native editing menus remain available.
Own non-system messages expose Edit and confirmed Delete in the timeline context
menu; all rows expose Copy message. Editing keeps the new-message draft intact.
Up Arrow in an empty composer opens the newest own message of that channel or thread
for editing; with no such message, or while suggestions show, the key acts normally.
Edits stay in their dialog on errors; unfinished edit dialogs are not restored
after restart. Server ownership, permissions and edit time limits remain authoritative.

## Durability and privacy

Drafts and pending sends use the existing account-scoped outgoing SQLite store,
separate from disposable cache. No new dependencies or telemetry were added.
Content and correlation markers never enter application logs or preferences.
Drafts/pending sends remain until sent, explicitly erased by the user, or removed
by confirmed sign-out. FileVault remains user controlled; stores are not separately
encrypted. The opaque UUID marker is sent as a post property for reconciliation
and follows the server's retention policy with that post.

Draft saves serialize before submission. The UI shows Saving draft until the
current edit commits and warns on failure. Already accepted draft saves retain
their original account-store handle across session expiry. Closing account handles
on logout fences delayed writes. Normal app termination waits for the last draft
save and keeps the app open on failure. Forced termination can interrupt the last
uncommitted edit; sending never starts before its outgoing record commits.

Lifecycle: `draft` → `sending` → `sent`, `failed`, or `outcomeUnknown`.
Successful confirmation records the server ID before updating cache/timeline and
removing the acknowledged outgoing record. A crash in this interval leaves a
confirmed `sent` record that is retired on restoration; REST reloads server content.
Legacy queued records become failed; legacy submitting/uncertain and interrupted
sending records become outcomeUnknown when their conversation opens. None replay
automatically. In-memory pending rows are bounded to 200 per conversation; new
sends stop at 190 pending records so a new draft always fits within the window.

Transport errors, cancellation, timeouts, malformed success and 5xx responses
are uncertain. Explicit authorization, validation and rate-limit rejection are
failed. Failed rows offer Retry. Each retry first checks recent server history.
Uncertain rows need an explicit duplicate-risk acknowledgment if history cannot
confirm acceptance, and are checked again immediately before submission.
There is no automatic resend, including after restart, cache reset or reconnect.

## Correlation and API compatibility

Create sends both `pending_post_id` and `props.mattermac_client_id`, using the
outgoing record's UUID. Mattermost's pending-ID cache can suppress immediate
duplicate submissions, but expires and is not durable across server restarts.
The client never treats it as an exactly-once guarantee. The persisted property
allows matching recent REST posts and live events by UUID, account user and channel.
No text/timestamp heuristic is used. A bounded latest-200 history check can prove
acceptance; absence cannot prove failure. Old, deleted, plugin-modified or otherwise
unavailable posts can remain unconfirmed and require the explicit warning before retry.
Other conversations reconcile when opened; selected pending messages can also be
checked manually. Reconnect alone never submits them.

Creation uses POST `/posts`; editing uses PUT `/posts/{id}/patch` with only message;
deletion uses DELETE `/posts/{id}`. Mutations never automatically retry.
`/config/client` supplies MaxPostSize where available; validation counts Unicode
scalars to match Go's rune count. Whitespace-only messages are blocked. If the
configuration cannot be fetched, server validation remains authoritative and
rejected content stays recoverable.

Contracts checked against tagged official sources:

- [11.7.11 post routes and validation](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/post.go)
- [11.7.11 creation and pending-ID cache](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/app/post.go)
- [11.7.11 post properties and rune validation](https://github.com/mattermost/mattermost/blob/v11.7.11/server/public/model/post.go)
- [11.7.11 client configuration route](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/config.go)

## Validation

`script/check.sh` checks strict formatting, core tests, hosted tests and signed
Release build. Final 2026-11-01 run passed strict formatting, 108 package tests,
hosted app tests, signed Release build and whitespace checks
(`tmp/phase8-check.log`). Native Debug local-test build and launch also passed
(`tmp/phase8-launch.log`). Synthetic regressions cover multiline/empty/Unicode validation,
draft switching/restart, expiry during a queued draft save, failed persistence
before transmission, timeouts before/after acceptance, interrupted sends,
cache rebuild, explicit retry, concurrent send suppression and edit/delete contracts.

Run `bash script/check_composition_server.sh` for loopback-only Compose
acceptance with the existing test credentials in ignored `.env`. It creates a new
private synthetic channel, verifies correlation through REST, immediate pending-ID
deduplication, multiline creation, length configuration, editing and deletion,
then deletes the synthetic post and archives the channel. It never targets production.
Passed against local Mattermost 11.9.1 on 2026-11-01.

Manual acceptance still needed: IME input, Return/Command+Return and configurable
send behavior, contextual menus, visual pending/error states, two-client live
reconciliation, physical network interruption and force-kill timing. Full
Instruments and Release memory measurements remain later performance gates.
