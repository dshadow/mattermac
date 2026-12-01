# Changelog

## [Unreleased]

## [0.2.0] - 2026-12-01

### Added

- Slash commands: messages starting with `/` now run as Mattermost commands
  instead of being posted. Start with `//` to post text that begins with a slash.
  Commands are never retried automatically. Replies only you can see appear
  above the composer, with an optional link you can open.
- Slash command autocomplete from the server, including plugin command arguments.
- `@` mention autocomplete anywhere in a message: channel members first, then
  other team members, plus `@here`, `@channel` and `@all`.
- Autocomplete keys: ↑/↓ to move, Tab or Return to accept, Esc to dismiss.
- Reaction tooltips show who reacted, for example "You, Alice and 2 others
  reacted with :+1:".

### Changed

- The composer's Attach files button is icon-only, with a tooltip.

### Removed

- Character counter under the composer, which flickered while typing. Messages
  over the server limit still cannot be sent.

## [0.1.1] - 2026-12-01

### Fixed

- Server no longer marks you Away while Mattermac runs in the background and you
  are using your Mac. Mattermac reports activity to the server at most once a
  minute, only while the Mac has had keyboard, mouse or trackpad input in the last
  5 minutes, so you still go Away after leaving your Mac. Statuses you set
  yourself are not changed.

## [0.1.0] - 2026-12-01

First public source release. Early development build, not ready for daily use.

### Added

- Sign-in with username/email and password, LDAP and optional MFA; sessions
  stored in macOS Keychain.
- Team, channel, direct and group message navigation with unread and mention badges.
- Timeline with Markdown, code highlighting, emoji, reactions, live edits and history.
- Composer with durable drafts, send recovery, editing, deletion and file attachments.
- Threads, people search for direct and group messages, and global message search.
- Native notifications and Dock badge; local message cache with reconnect recovery.
- Release entitlements file limited to App Sandbox, outgoing network and
  user-selected file access; Release builds no longer carry `get-task-allow`.
- `Makefile` for build, run, test, lint and release tasks.
- `script/build_release.sh` and `docs/distribution.md`.
