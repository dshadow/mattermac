# Threads

Phase 9 adds a resizable native thread pane. Choose a reply count, Reply in thread,
View thread, or the Open thread context action. Root posts and replies resolve to
the same root identifier. The root stays above the reply history. Own messages
support native copy, edit and confirmed delete actions; server permissions apply.

One app-owned `ThreadSession` shares selection across windows, retains it when
switching channels and refreshes it after reconnect. Closing the pane does not
erase its draft. Thread selection is session-only; reply drafts and pending sends
survive restart. The channel and thread use separate `MessageComposition` instances
and durable records scoped by both channel and root identifier. Normal quit waits
for both draft writers. Existing account fencing, reauthentication and confirmed
logout cleanup cover both composers. No additional dependencies were introduced.

## History and synchronization

The authenticated API request is `GET /api/v4/posts/{root_id}/thread`, with explicit
`perPage=100`, `direction=up` and `collapsedThreads=true`. Older pages send both
`fromPost` and `fromCreateAt`. These parameters were checked against the
[Mattermost 11.7.11 API implementation](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/post.go).
Omitting `perPage` would request unbounded history on these server versions.

Responses are limited to 100 replies plus the root. The visible reply window holds
at most 200 posts; older paging drops newer rows as needed. Latest replies replaces
the window with recent server history. Live replies do not displace a window opened
with Load older replies. Scrolling away from the bottom also suspends automatic
scrolling and exposes a new-activity action. Authors use the existing bounded cache.

The shared WebSocket routes accepted posts, edits and deletions into the thread.
Draft submissions use `root_id`; uncertain sends check bounded thread history by
their persisted correlation marker before offering an explicit retry. A missing
match is never treated as proof of failure and is never automatically resubmitted.

REST and live results use the same cache revision/tombstone rules. Thread imports
preserve the channel's cached window and checkpoint. A latest thread page marks
missing previously visible replies deleted only inside its covered time interval,
with an import ticket protecting concurrent writes. In-flight edits and deletions
are merged before publication. Canceled, closed and old-account requests cannot
publish results. Permission failures clear thread content and trigger shared
membership recovery. Reconnect refreshes the active thread from the server.

Reply counts use server `reply_count` metadata and loaded-reply counts. Active
thread counts update for inserted/deleted visible replies; refresh retrieves the
authoritative total. Counts elsewhere reflect the last channel snapshot.

## Activity and privacy

New activity indicates live replies by other users when the thread has no active
reader at the latest replies. History imports and reconnect snapshots do not
manufacture unread activity. Reading in one active window clears the local hint.
Activity hints hold at most 200 root identifiers in memory and disappear on logout
or restart. This is not collapsed-thread following, a persisted unread inbox, or
server read-receipt synchronization. Those behaviors remain future work.

Thread messages use existing account cache retention and cleanup. Drafts remain in
the durable outgoing store until sent or explicitly discarded through logout.
Storage relies on macOS permissions and user-controlled FileVault; no additional
application encryption is claimed. HTTP logs contain fixed operation metadata,
never message text or tokens. Test fixtures use synthetic local-server data.

## Validation

- Synthetic tests traverse 1,000 replies sharing a timestamp with a 200-reply bound.
- Tests cover concurrent edits/deletions during REST, authoritative missing-post
  recovery, closed-request fencing, activity readers, account reset, independent
  channel/thread drafts across restart and uncertain thread-send reconciliation.
- Cache regression covers channel window/checkpoint preservation, missing-reply
  tombstones and concurrent writes surviving a stale authoritative import.
- `script/check_threads_server.sh` runs opt-in acceptance against the loopback
  Compose server. It creates a private synthetic channel, seeds 105 replies, checks
  bounded API pages and reply totals, opens two independent WebSocket clients,
  sends through the durable composer, verifies peer edits/deletes and reconnect
  recovery, then deletes the thread and archives the channel. It uses two client
  instances of one test account; distinct-user visual interaction is still manual.

Evidence: `tmp/phase9/local-server.log`, `tmp/phase9/check.log` and
`tmp/phase9/launch.log`. Full Release/Instruments memory and accessibility/visual
acceptance remain unmeasured; the prior documented benchmark remains the latest
memory evidence.
