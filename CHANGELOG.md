# Changelog

## [Unreleased]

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
