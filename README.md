# Mattermac

A native, open-source Mattermost client for macOS, built with SwiftUI.
The goal is a lightweight app for everyday messaging that feels at home on your Mac.

**Early development:** native username/password sign-in, optional MFA, saved
sessions and sign-out are available. Native team and channel sidebars show public,
private, direct and group conversations with unread and mention indicators. The
timeline opens recent messages and loads older history as you scroll,
with author names, avatars, timestamps, grouped messages, native Markdown,
live edits, deletions, reactions and reconnect recovery. Recent
messages are cached across restarts, with configurable retention in Settings.
Native message composition, durable drafts, send recovery, editing and deletion
are available. A native thread pane supports paginated replies, separate reply
drafts, editing, deletion and live updates.
Connection errors explain DNS, certificate, permission and server failures. Unconfirmed sends
are preserved for delivery checks; unsaved drafts block normal Quit until saving succeeds.
Reaction chips show counts and your participation; click to add/remove a reaction
or use the searchable picker for standard and server custom emoji.
Find people and open direct or group conversations from the toolbar, with unread
message counts, recent conversation ordering and server-supported user presence.
Native notifications support mentions and direct/group messages while the app is
running and connected. Click a notification to open its conversation or thread.
Notifications respect server desktop settings, muted channels and Do Not Disturb;
macOS controls permission, Focus and sounds. Notification text hides message contents.
The Dock badge counts mentions and unread direct/group messages. No new notifications
arrive while Mattermac is fully quit. See [notification details](docs/notifications.md).
Global message search opens from the toolbar or Shift-Command-F. Results show message
text and conversation context; opening one shows its historical context in the original
conversation. Search supports server syntax and pagination where the backend allows it.
See [search details](docs/search.md).
It is not ready for daily use.

Mattermac is an independent project, not affiliated with Mattermost, Inc.

## Getting started

Mattermac is currently available as source code. Packaged app downloads are planned
for a later stage.

To build and try it, you need:

- An Apple Silicon Mac running macOS 27.0 or later.
- Xcode 27.0 with the macOS SDK and Swift 6.4.

1. Download or clone this repository.
2. Open `Mattermac.xcodeproj` in Xcode.
3. Select the **Mattermac** scheme and **My Mac** destination.
4. Choose **Product → Run** (`⌘R`).

Local builds use the stable self-signed `Mattermac Local` identity. Set up signing
as described in the [signing guide](docs/signing.md); a paid Apple Developer
account is not required. Keep the same identity for Keychain access across builds.

Enter your server's HTTPS base URL, including any deployment subpath, then your
Mattermost username or email and password. If MFA is enabled, enter a fresh
authentication code. LDAP credentials are verified by your Mattermost server.
SSO browser flows are not supported yet.

The session token and account identity are stored in macOS Keychain; passwords
and MFA codes are never saved. On reopening, the app verifies the saved session
with the server. An expired session requires signing in to the same account.
Sign out (Settings → Account) before switching accounts. Sign-out removes local credentials and
attempts server revocation; if offline, server revocation cannot be confirmed.

Choose a team, then a channel or direct message after signing in. Use
New conversation (Shift-Command-N) to find people,
select one recipient for a direct message or multiple recipients for a group.
Direct and group conversations appear across teams, newest activity first.
Hover over a direct-message presence indicator to see the user's status.
Your selected conversation is restored after restart. Use the Conversation menu for keyboard navigation:
Option-Command-1 focuses teams, Option-Command-2 focuses channels, and
Option-Command-Up/Down switches conversations. Arrow keys navigate each sidebar.
Command-F focuses the channel filter in the current team, including direct and group
conversations. Return opens the first match; Escape clears the filter. This searches
joined conversations by name, without making a server request.
Sidebars resize and collapse using standard macOS controls; appearance follows macOS.
Mattermac uses one main window. Close, minimize, zoom and full screen use standard
macOS controls; reopen the main window from the Window menu. Settings (Command-comma)
and About Mattermac are available in the application menu. Text supports native
selection, copy/paste and context menus; important controls expose accessibility labels.
Unread and mention indicators reflect server state, including reads from other clients.
Channels are marked read when the active window shows the latest messages; loading
history or leaving the window in the background does not mark them read. Muted
channels show a bell-slash icon and retain server mention badges.
Use Reconnect to retry failed loading. Connection status shows when recent messages
have recovered after a network interruption or wake. Previously opened messages
load from local cache after session verification, followed by server updates.
Settings defaults to 30 days of inactive cache retention. Local data relies on
macOS permissions and your FileVault settings; it is not independently encrypted.
Sign-out removes account cache and unsent work after confirmation.
Scroll upward or choose Load older messages to read history. The timeline keeps
a bounded window; choose Latest messages to return to the live end. New messages
wait behind that button while you read older posts. Messages support bold, italic,
strikethrough, headings, quotes, lists, tables, links, inline and fenced code,
mentions and channel references. Common code languages receive syntax highlighting.
Standard emoji and server custom emoji render inline; unavailable custom emoji
keep their text aliases. Remote Markdown images are not fetched.
Write multiline messages below the timeline. Command+Return sends by default;
Return adds a new line. Select Return in Settings to send with Return instead. Command+Return always
sends from the editor you are typing in. Drafts follow each conversation and survive restart. Failed sends stay
visible with Retry; unconfirmed deliveries are checked before offering a retry
that could duplicate a message. Right-click your message to edit or delete it;
right-click any message to copy its text. Server permissions and edit limits apply.
Choose Reply in thread, a reply count, or View thread below a message to open its
thread beside the channel. Load older replies to page through history; Latest
replies returns to the live end. Thread drafts survive restart independently from
channel drafts. The open thread follows app windows and returns when you switch
back to its channel. New activity labels track live thread activity during this
session; they do not update Mattermost's server read receipts.
Attach files with the paperclip, drop files onto the composer, or paste clipboard
images. Uploads show progress and can be canceled; uploaded attachments remain in
saved drafts until sent or removed. Messages can contain files without text.
Image thumbnails open a native preview. Download saves a file to your chosen
location; Open downloads and opens supported file types with their macOS application.
Transfers respect server limits and a local 128 MiB file/cache limit. Large images
use reduced previews; exported downloads remain yours after sign-out.

## Development

The app lives in `Mattermac/`, shared logic in `Packages/MattermacCore/`, and
app tests in `MattermacTests/`. Assets are in `Mattermac/Resources/`.
There are currently no third-party dependencies.

Run these commands from the repository root with Xcode selected as the active
developer directory.

Build the app:

```sh
xcodebuild -project Mattermac.xcodeproj -scheme Mattermac -destination 'platform=macOS,arch=arm64' -derivedDataPath tmp/DerivedData build
```

Run app tests:

```sh
xcodebuild -project Mattermac.xcodeproj -scheme Mattermac -destination 'platform=macOS,arch=arm64' -derivedDataPath tmp/DerivedData test
```

Run shared logic tests separately:

```sh
swift test --package-path Packages/MattermacCore --scratch-path tmp/PackageBuild -Xswiftc -warnings-as-errors
```

Use two-space indentation and follow `.swift-format`. Check formatting with
Xcode’s bundled formatter:

```sh
xcrun swift-format lint --strict --recursive Mattermac MattermacTests Packages/MattermacCore/Package.swift Packages/MattermacCore/Sources Packages/MattermacCore/Tests
```

To apply formatting, replace `lint --strict` with `format --in-place`.
Swift warnings fail builds. Before opening a pull request, run the tests and
formatter, describe your changes, and include screenshots for UI changes.

## Roadmap and documentation

- [Roadmap](TODO.md): planned features and implementation tasks.
- [Progress](PROGRESS.md): current work and validation results.
- [Architecture decisions](DECISIONS.md): design choices and rationale.
- [Signing guide](docs/signing.md): signing setup and credential persistence requirements.
- [Security review](docs/security.md): credential storage, TLS, logout and residual limits.
- [Real-time synchronization](docs/realtime.md): connection lifecycle and recovery boundaries.
- [Local persistence](docs/persistence.md): cache retention, migrations and durable unsent work.
- [Message composition](docs/composition.md): drafts, sending, recovery, editing and deletion.
- [Threads](docs/threads.md): thread history, replies, local activity indicators and recovery.
- [Direct messages](docs/direct-messages.md): finding people, groups, presence and unread counts.
- [Read state](docs/read-state.md): read acknowledgements, unread counts and muted channels.
- [Message formatting](docs/message-formatting.md): Markdown, code highlighting and emoji support.
- [Distribution](docs/distribution.md): release builds, install, permissions, versioning and rollback.
- [Changelog](CHANGELOG.md): release history.

## License

Mattermac is licensed under the [MIT License](LICENSE).
Bundled emoji aliases derive from GitHub gemoji v4.1.0 under its
[MIT License](Packages/MattermacCore/Sources/MattermacCore/Resources/gemoji-LICENSE.txt).
