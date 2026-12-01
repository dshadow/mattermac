# Read state and unread indicators

Channel badges use authoritative server `total_msg_count - msg_count` (clamped to
zero) and nonnegative membership `mention_count`. Public/private channels show
unread activity separately from numeric mentions; DMs/groups also show numeric
message counts. Unknown totals do not invent activity. Team dots aggregate their
channels. Counts remain in memory and are cleared on logout/permission invalidation.

Membership `notify_props.mark_unread = mention` suppresses ordinary unread emphasis
and DM/group activity counts, with a bell-slash icon. Server mention badges remain.
Mattermost counts DM activity as mentions even without an explicit @mention, so
muted DMs can still carry those badges. Desktop/push notification delivery settings
do not erase unread activity; mention eligibility, including channel-wide mentions,
is calculated by the server. Preferences are consumed, not edited by this UI.

Only a key, active window displaying the latest channel timeline acknowledges a
read. The timeline must be within 100 points of its bottom, with scrolling idle,
no older-history view and no deferred arrivals. A cancellable 500 ms dwell coalesces
bursts. Focus loss, scrolling away, switching channel, new arrivals, recovery and
session changes invalidate the pending receipt. Fetching history, restoring cache,
opening a thread or receiving a post alone never sends an acknowledgement.
Multiple windows coalesce matching receipts. Reconnect clears receipt deduplication.

The client posts `channel_id`, an empty `prev_channel_id`, and
`collapsed_threads_supported: false` to `channels/members/me/view`. The channel
timeline includes replies, so read counters use non-collapsed semantics. Leaving a
channel does not acknowledge the previous one. Independent collapsed-thread read
receipts remain outside this phase; thread activity labels remain session-local.

Writes are not automatically replayed. On success, refresh server counters rather
than optimistically zeroing badges. On failure, retain counts and show a reconnect
hint; unauthorized responses expire the session. In-flight requests may already be
accepted when focus changes. The server endpoint acknowledges its current channel
state, not a particular post ID, so an arrival concurrent with that write can be
included; subsequent events and authoritative refreshes reconcile the result.

Post/deletion, read/unread, thread-read and preference events trigger a coalesced
500 ms REST refresh. Events during a refresh request another pass; each completed
snapshot publishes so continuously busy channels do not starve updates.
Reconnection reloads channel totals and memberships, including teamless
DMs/groups. No idle polling, additional persistent store, credentials in logs or
third-party dependencies are added.

Contracts verified against Mattermost 11.7.11
[channel API](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/channel.go)
and [view model](https://github.com/mattermost/mattermost/blob/v11.7.11/server/public/model/channel_view.go).
Automated tests cover server counts/muting, authenticated non-replayed view writes,
fetch neutrality, cancellation, channel switching/new arrivals, read failures,
session expiry, other-client read events and reconnect/preference reconciliation.
`script/check_direct_messages_server.sh` also covers local Compose 11.9.1 native
acknowledgement, REST reads representing another client, mention clearing, mute
preference events and unread recovery after suspension. It creates synthetic peers,
deletes authored posts and deactivates peers; synthetic conversation metadata remains.

Manual acceptance: compare with the official/web client, read a channel at its live
end, scroll into history, switch channels during arrivals, background/refocus windows,
mute/unmute channels in the other client, and sleep/wake. Confirm ordinary activity
and server mentions separately. Official-client visual parity and Release/Instruments
performance measurement remain manual release gates.
