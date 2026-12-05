# Direct and group messages

Choose an existing Direct Messages or Group Messages sidebar row to read history,
send messages, reply in threads, or edit/delete your messages. These conversations
use the same bounded timeline, durable drafts/outbox, revision reconciliation,
cache retention and confirmed sign-out cleanup as ordinary channels.

Choose **Conversation → New Conversation** (Shift-Command-N). Search by username or
name, select one recipient for a DM or two to seven recipients for a group, and
choose **Open conversation**. Selected recipients remain selected across searches;
click them again or use Clear recipients to remove them. Server permissions and
directory visibility apply. Opening the same participant set returns the existing
conversation. Failed creation is never automatically replayed; retry explicitly.

Direct/group sections sort by server `last_post_at`, newest first, with channel ID
as a deterministic tie breaker. The timestamp travels with cached channel metadata,
so ordering survives restart. A complete joined-channel snapshot includes accounts
with no teams. Live membership events trigger reconnect/reconciliation; new posts
coalesce a metadata refresh after 500 ms. Unknown incoming conversations are picked
up by that authoritative membership refresh.

Numeric DM/group badges show the server total message count minus the member's
read count, clamped at zero; mention counts remain available to accessibility.
Opening a conversation does not acknowledge reads yet. Read receipts, collapsed
thread unread semantics and focused-window read policy belong to Phase 11.

DM presence uses an initial REST snapshot and live `status_change` events. Presence
is hidden while disconnected; unsupported/forbidden presence does not block the
conversation list. Hover over the presence indicator or use VoiceOver to read its
status. Presence is advisory: the server controls its availability and freshness.

Your own presence stays Online while you use your Mac, even with Mattermac in the
background. While the system idle time (any input, any app) is under 5 minutes,
the live socket sends `user_update_active_status` (`manual: false`) at most once a
minute and again after each reconnect. After 5 idle minutes it stops, so the
server's away timeout applies. Manual statuses are left unchanged.

## Bounds and privacy

- Directory search debounces 300 ms, caps input at 128 characters and requests at
  most 50 users. Queries travel in authenticated POST bodies, never URL parameters.
- Search results and presence remain in memory; closing the picker clears results.
  Search/create responses carry session fences, so logout rejects late results.
- Only existing minimal profile fields are decoded. No directory export, email
  collection, search analytics or new persistent personal-data store is introduced.
  Purpose is user-requested messaging on the user's configured server.
- Membership metadata remains capped at 10,000 channels. Profile/presence requests
  use batches of at most 200 IDs. No presence polling runs while idle.
- Existing operation-only HTTP logging excludes search terms, recipient IDs,
  message content and credentials. Existing account isolation and retention apply;
  local data relies on user-controlled FileVault, not app database encryption.

## Validation

`script/check.sh` runs deterministic contract, ordering, unread, session-fence,
permission, optional-presence and teamless live-delivery tests, alongside the
existing message/draft/thread suite and app builds.

For real server acceptance, run:

```bash
bash script/check_direct_messages_server.sh
```

This requires the existing loopback Compose server, its enabled local mmctl
socket and the local credentials documented in [local-testing.md](local-testing.md).
The script creates two temporary synthetic peers with verified `example.com`
addresses through mmctl; it does not change server registration settings. Generated
passwords exist only in process environment/arguments. It tests the existing
account against a distinct, teamless peer using two native WebSocket sessions and
official REST endpoints: user search, idempotent DM opening, history, durable
composer send, peer reply, unread counts, presence, group delivery, disconnected
catch-up and recent ordering. Test posts are deleted using their authors' sessions;
both temporary peers are deactivated by an EXIT trap. Synthetic inactive peer and
DM/group metadata can remain in the disposable server. No production requests.

2026-11-01: Compose Mattermost 11.9.1 acceptance passed. UI interaction with the
official web/desktop client, VoiceOver/keyboard inspection and Release/Instruments
memory measurements remain manual validation gates. Automated clients exercise
the real server protocol; they do not establish visual acceptance in official apps.

Contracts checked against Mattermost 11.7.11 sources:
[channels](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/channel.go),
[users](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/user.go),
[presence](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/status.go).
