# Message search

Choose **Conversation → Search Messages** (Command-F). Enter a query and press Return
or Search. Search covers teams and conversations visible to your authenticated account.
**Search in** starts with the open conversation, or with the thread when Command-F is
pressed in a thread window; it also offers all teams or one team. Conversation and
thread scopes add `in:<channel name>` to the query and drop any result outside the
conversation or thread; the server cannot search within one thread, so a thread page
can show fewer results than the server returned. Results show conversation names
when already available, message text, and dates; no profile, avatar, attachment, or
reaction requests run for result rows.

Queries pass unchanged to Mattermost. Common syntax includes `from:username`,
`in:channel-name`, `before:YYYY-MM-DD`, `after:YYYY-MM-DD`, and quoted phrases.
**Match any term** selects the server's OR search behavior. Date searches receive
the Mac's current UTC offset in seconds. The server controls language handling,
indexing, supported operators, visibility, and availability. Archived channels are
excluded. Errors offer a retry without exposing server response bodies.
Select a team in **Search in** when using `in:channel-name`: the tested global
endpoint cannot resolve names without team context. All teams remains the default
for ordinary queries; a selected team uses Mattermost's team search endpoint.

Previous/Next replace the current page. Mattermac requests 50 results per page and
accepts at most 1,000 from backends with a fixed window. Some SQL search backends
ignore paging; a repeated page stops Next and explains that the query needs refining.
There is no client-side scan of channel history or promise of exhaustive results.

Open a result to revalidate its message and channel permissions, select its original
conversation, and show highlighted historical context. The client requests 25 posts
before and after the target (at most 101 accepted records including defensive server
tolerance). Choose Open thread to read/reply in its thread, or use the channel composer
for a new channel message. **Recent messages** returns to the normal timeline.
If the target has been deleted or access revoked, opening fails visibly.

Search snapshots do not enter the local cache, mutate synchronization checkpoints,
produce mention notifications, or mark channels read. Live edits/deletions update
resident results/context. Connection failures close context so missed events cannot
leave it displayed indefinitely. Queries/results clear when the search sheet closes;
context clears when leaving its channel, on permission invalidation, and on logout or
session expiry. Request/account fences reject late responses. Queries travel only in
authenticated POST bodies; existing HTTP logs record fixed operation/status metadata.

API contract references:

- [Mattermost 11.7.11 route registration](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/post.go)
- [Search request and history parameters](https://github.com/mattermost/mattermost/blob/v11.7.11/api/v4/source/posts.yaml)

Validation uses synthetic HTTP fixtures and an opt-in loopback Compose test in
`script/check_search_server.sh`. Production search remains unverified. Native keyboard,
VoiceOver, target scrolling, and representative memory profiling remain manual gates.
