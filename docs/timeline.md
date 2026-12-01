# Message timeline

The read-only channel timeline starts with at most 200 recent posts. Scroll toward
the top, or choose **Load older messages**, to request a 100-post page using the
oldest server post ID as the `before` cursor. A history window retains at most 400
posts and evicts from its newest edge. **Latest messages** returns to the recent
window. Reading arbitrarily old history never accumulates the whole channel.

SwiftUI `ScrollView` and `LazyVStack` render nearby rows. Stable post IDs and a
bound scroll position preserve the reading anchor on prepend. Near the bottom
(within 100 points), incoming posts follow automatically. When any open window
is reading above that threshold, new posts are persisted but held out of the
shared visible window, with a latest-message button. This keeps a long stream
from evicting the reading anchor. Windows share channel/history selection.
Startup can show a partial cache before server recovery expands the window.
Initial bottom placement completes after that first recovery; scrolling manually
or choosing older history cancels the pending startup jump.
Edits and deletions continue to update displayed posts. Reconnect, channel switch,
and explicit latest-message navigation restore the recent window.

Rows show author names, native profile images, localized dates/times, an edited
indicator (`edit_at`, not reaction-driven `update_at`) and system-message styling.
Same-author posts group within five minutes on the same calendar day. Profile
lookup failure falls back to an unknown author and a person symbol. Visible rows
request profiles with at most four concurrent lookups. The session retains at
most 64 author/avatar entries; each avatar is limited to 256 KiB compressed and
decoded as a thumbnail of at most 64 pixels. These entries stay in memory and are
cleared on logout/account reset or permission invalidation. No new disk cache or
external service is introduced. Message cache retains its existing Settings policy.

`MessageTextView` is shared presentation for channels, DMs and threads.
Foundation renders inline Markdown; bounded native block layout handles lists,
quotes, headings, tables and backtick/tilde code fences, including unclosed fences.
Mentions and channel references receive native emphasis. See [message formatting](message-formatting.md)
for emoji, highlighting, input bounds and supported syntax.
Remote Markdown images and HTML are not rendered as web content. Link opening
permits HTTP, HTTPS and mailto only and requires a user click. No browser view,
Markdown dependency, automatic link preview or read acknowledgement is added.

History responses pass through the cache repository before publication, so
durable tombstones and newer revisions win over delayed pages. Coordinator
generation/window tickets fence old responses; cancellation and run fences stop
history from crossing logout, permission cleanup or channel changes. A failing
page retains existing rows and exposes Retry. Empty/no-progress responses end
paging. Older history currently requires a connection; offline startup restores
the recent cached window. History reactions are deferred; live reaction deltas
and the recent-window baseline remain supported.

## Contract references

Verified against Mattermost 11.7.11 API v4 specifications:
[post cursor pagination](https://github.com/mattermost/mattermost/blob/v11.7.11/api/v4/source/posts.yaml)
and [authenticated profile images](https://github.com/mattermost/mattermost/blob/v11.7.11/api/v4/source/users.yaml).
HTTP client preserves configured deployment subpaths and redirect/TLS policies.

## Validation and performance

Hosted regressions cover immediate and delayed startup plus a partial cache that
expands during recovery. With the local Compose server already running,
`bash script/check_timeline_server.sh` checks the same cache-to-live transition
against existing messages using the test credentials in `.env`. It creates no
server messages. Its separate test build disables sandboxing only so disposable
cache files stay under project `tmp/`; normal app builds retain sandboxing.

Core regressions cover 10,000-post backward traversal with a 400-post bound,
duplicate-free ordering, overlapping pages, concurrent edits/deletes, stale window
tickets, paused readers, duplicate arrivals, grouping, code fences, safe links,
authenticated endpoints, retry, history exhaustion, shutdown and author cleanup.

`MattermacTests/TimelineBenchmarkTests.swift` provides an opt-in hosted SwiftUI
probe. It uses a 900×600 window, synthetic HTTP/socket transports, generated
10,000-post history, essential Markdown and three complete backward passes.
The fixture generates only requested pages and makes no network requests.
It measures process `TASK_VM_INFO.phys_footprint` after each pass and wall time
for page delivery plus synchronous layout and programmatic AppKit scrolling.
The time includes a 10 ms completion poll; it is not a frame-time measurement.

Measured 2026-11-01 on MacBookPro18,3, 16 GiB RAM, macOS 27.0.1, Xcode 27.0,
Debug hosted app with synthetic transports (no network/server latency): median
48.69 ms, worst 79.00 ms per page/layout/scroll operation. Process footprint was
60.23 MB before opening data and 75.43, 71.81, 71.55 MB after successive complete
passes (decimal MB). An earlier run measured median/worst 48.69/91.03 ms and
73.27, 76.55, 77.43 MB after passes. These short runs show bounded retained post
counts and no continuing large memory rise, not a long-duration leak guarantee.
Evidence: `tmp/phase7-benchmark.log`, both result bundles under
`tmp/TimelineBenchmarkDerivedData/Logs/Test/`, and exported stdout in
`tmp/phase7-final-diagnostics/`. Fixture and core tests are present in the working
tree implementing Phase 7; it has no separate commit/revision yet.

Run with:

```sh
TEST_RUNNER_MATTERMAC_TIMELINE_BENCHMARK=1 xcodebuild -project Mattermac.xcodeproj -scheme Mattermac -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath tmp/TimelineBenchmarkDerivedData ENABLE_HARDENED_RUNTIME=NO -only-testing:MattermacTests test
```

This test-only build disables hardened runtime to load hosted test frameworks;
normal Debug/Release apps retain their existing signing configuration.
Release performance targets, Instruments frame pacing/leaks and sustained
interactive scrolling remain release gates. This probe does not establish 60 FPS.

## Manual visual acceptance

Using local synthetic messages, open a channel with more than 1,000 posts.
Confirm initial bottom placement, upward infinite paging and stable partially
visible text during prepend. While midway through history, send/edit/delete
messages from a second local client. Confirm the reading position remains stable,
the new-message button appears and Latest messages restores recent content.
At the bottom confirm automatic following. Repeat with two app windows, window
resizing, dark/light appearance and large accessibility text. Test unavailable
profiles, malformed/long code fences, unsafe Markdown URLs and network recovery.
Two-client and visual acceptance are separate from synthetic benchmark evidence.
