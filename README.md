# Mattermac

A native, open-source [Mattermost](https://mattermost.com) client for macOS, built with SwiftUI.
Lightweight, fast, and designed to feel at home on your Mac.

> **Early development.** Mattermac is not ready for daily use yet.

Mattermac is an independent project, not affiliated with Mattermost, Inc.

## Features

- **Sign-in:** username/email and password, LDAP, and MFA. Sessions are stored in
  macOS Keychain; passwords are never saved. SSO is not supported yet.
- **Teams and channels:** public, private, direct and group conversations with
  unread and mention badges, muted channels, and quick filtering.
- **Messages:** Markdown, code highlighting, emoji (including custom server emoji),
  reactions, live edits and deletions, and infinite history scrolling.
- **Composing:** multiline editor, drafts that survive restart, send recovery,
  editing, deletion, and file attachments (drag, drop or paste).
- **Threads:** reply in a side pane with its own drafts and live updates.
- **Direct messages:** find people and start direct or group conversations,
  with presence indicators.
- **Search:** global message search with server syntax support.
- **Notifications:** native macOS notifications for mentions and direct messages,
  plus a Dock badge. They respect server settings, muted channels and Focus.
- **Offline-friendly:** recent messages are cached locally and the app recovers
  automatically after network drops or sleep.

## Keyboard shortcuts

| Action                     | Shortcut      |
| -------------------------- | ------------- |
| Send message               | ⌘ Return      |
| New conversation           | ⇧ ⌘ N         |
| Search messages            | ⇧ ⌘ F         |
| Filter channels            | ⌘ F           |
| Focus teams / channels     | ⌥ ⌘ 1 / ⌥ ⌘ 2 |
| Previous / next conversation | ⌥ ⌘ ↑ / ⌥ ⌘ ↓ |
| Settings                   | ⌘ ,           |

Return-to-send can be enabled in Settings.

## Getting started

Packaged downloads are planned. For now, build from source.

**Requirements**

- Apple Silicon Mac with macOS 27.0 or later
- Xcode 27.0 (Swift 6.4)

**Steps**

1. Clone this repository.
2. Set up local signing as described in the [signing guide](docs/signing.md)
   (no paid Apple Developer account needed).
3. Open `Mattermac.xcodeproj`, select the **Mattermac** scheme and **My Mac**.
4. Press **⌘R** to run.
5. Enter your server URL (including any subpath), then sign in.

## Development

Project layout:

- `Mattermac/` — the app
- `Packages/MattermacCore/` — shared, UI-independent logic
- `MattermacTests/` — app tests

There are no third-party dependencies.

```sh
# Build
xcodebuild -project Mattermac.xcodeproj -scheme Mattermac -destination 'platform=macOS,arch=arm64' -derivedDataPath tmp/DerivedData build

# App tests
xcodebuild -project Mattermac.xcodeproj -scheme Mattermac -destination 'platform=macOS,arch=arm64' -derivedDataPath tmp/DerivedData test

# Core package tests
swift test --package-path Packages/MattermacCore --scratch-path tmp/PackageBuild -Xswiftc -warnings-as-errors

# Check formatting (use `format --in-place` to fix)
xcrun swift-format lint --strict --recursive Mattermac MattermacTests Packages/MattermacCore/Package.swift Packages/MattermacCore/Sources Packages/MattermacCore/Tests
```

Code uses two-space indentation per `.swift-format`, and warnings fail the build.
Before opening a pull request, run the tests and formatter, describe your changes,
and include screenshots for UI changes.

## Documentation

- [Roadmap](TODO.md) · [Progress](PROGRESS.md) · [Changelog](CHANGELOG.md)
- [Architecture decisions](DECISIONS.md)
- Guides: [signing](docs/signing.md), [distribution](docs/distribution.md),
  [security](docs/security.md)
- Features: [authentication](docs/authentication.md), [navigation](docs/navigation.md),
  [timeline](docs/timeline.md), [attachments](docs/attachments.md),
  [reactions](docs/reactions.md), [notifications](docs/notifications.md), [search](docs/search.md),
  [threads](docs/threads.md), [direct messages](docs/direct-messages.md),
  [message composition](docs/composition.md),
  [message formatting](docs/message-formatting.md), [read state](docs/read-state.md)
- Internals: [real-time sync](docs/realtime.md), [local persistence](docs/persistence.md)

## License

[MIT](LICENSE). Bundled emoji aliases derive from GitHub gemoji v4.1.0
([MIT](Packages/MattermacCore/Sources/MattermacCore/Resources/gemoji-LICENSE.txt)).
