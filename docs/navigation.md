# Native navigation

The authenticated window uses SwiftUI's three-column `NavigationSplitView` with
resizable native lists and system appearance. Teams appear on the left; public,
private, direct and group conversations occupy separate sections in the middle.
Direct and group conversations are available across teams. Unknown channel types
appear under Other Channels. Selecting a team selects its first channel; selecting
a direct message retains the current team. The existing account cache restores
the selected channel and its team after restart. Multiple windows share the active
conversation, matching the app-wide synchronization session.

The Conversation menu exposes focus (Option-Command-1/2), previous/next conversation
(Option-Command-Up/Down) and reconnect (Option-Command-R). Native lists support
arrow keys and accessibility labels. View menu sidebar controls remain available.
Loading, connection loss, failed metadata refresh, empty teams/channels and empty
conversations have dedicated states. Account identity stays visible below teams.

Unread dots compare the server channel `total_msg_count` to the current membership's
`msg_count`. Mention badges use nonnegative `mention_count`; unknown counts produce
no invented unread values. Team dots aggregate their channels. Counts refresh after
connection recovery and coalesced post/read events, without polling while idle.
Phase 11 adds visible-channel acknowledgements, mute policies and read reconciliation;
see [read state](read-state.md). Existing server sidebar favorites/custom categories
are not imported.

DM usernames resolve only conversation peers through authenticated, bounded batches.
Missing profiles use a neutral conversation label. Profiles and badges remain in
memory; teams and selection use the account-scoped cache. Account/session fences
and cancellation reject stale sidebar refreshes. No message writes are added.

API contracts checked against the tagged Mattermost 11.7.11 definitions:
[channel memberships](https://github.com/mattermost/mattermost/blob/v11.7.11/api/v4/source/channels.yaml)
and [users by IDs](https://github.com/mattermost/mattermost/blob/v11.7.11/api/v4/source/users.yaml).

Validation covers API request methods/paths/bodies, profile batch limits, channel
grouping and fallback names, count comparisons, cached team/selection restore,
read-event refresh and logout/permission cleanup. Full local-server visual acceptance
remains manual: sign in, visit two teams and a DM, restart, resize/collapse columns,
switch light/dark appearance, and exercise each menu shortcut. Do not use production
messages as test fixtures. Rendering and scrolling performance remain later gates.
