# Changelog

## [Unreleased]

## [0.4.1] - 2026-12-06

### Changed

- Messages taller than 400 points are shortened with a fade and a Show more
  button. In bubble mode the button sits next to the message time. Show less
  shortens the message again.

### Fixed

- Scrolling up past a very long message no longer jumps back to the latest
  messages.

## [0.4.0] - 2026-12-05

### Added

- The emoji picker has a skin tone selector. Emoji that support skin tones use
  the chosen tone. The tone is saved to your Mattermost account and shared with
  the official apps.
- The emoji picker's top section shows your recently used emoji, most used first.
  The list is saved to your Mattermost account and shared with the official apps.
- The message composer and the edit message sheet have an emoji button. The
  chosen emoji is inserted at the cursor as a `:name:` shortcode.
- Messages have a Copy link button next to Add reaction and Reply in thread, and
  a Copy link item in the context menu. The link matches the web app's permalink.
  Add reaction and Copy link appear while the pointer is over the message.
- Message links to your server (`…/team/pl/<id>`) open the message in the app,
  highlighted in its conversation. A link to a thread reply also opens the
  thread. In a thread, a link to a message of that thread scrolls to it.
  Unavailable messages open in the browser. The pointer turns into a
  hand over links in messages.
- The Conversation menu has a New Conversation… item (Shift+Command+N).
- Settings are split into Account, Appearance, Messages, Notifications and
  Storage tabs.
- The Account tab lists your teams. You can join open teams, leave a team, and
  create a team. Team admins can edit a team's name, description, and whether
  anyone on the server can join.

### Changed

- Command-F searches messages, starting in the open conversation. In a thread
  window it starts in that thread. The Search in menu also offers all teams or
  one team. Find Channel moves to Shift-Command-F.
- Teams and channels share one sidebar, with your account status in the toolbar
  above it. Hiding the sidebar hides both.
- The channel filter field appears only after Shift-Command-F. Return opens the
  first match and Escape closes the filter.
- The Favorites section is hidden until you add a favorite.
- The window toolbar shows the conversation name beside up to two lines of the
  channel header, and the favorite, mute, members and pinned buttons. Click the
  name for Channel Settings and the header for the full text. Both are also in
  the toolbar's More (…) menu.
- Settings lists the domains integration icons may load from, one per row with
  a remove button. Type a domain and press Add or Return to add it.
- Thread windows show the thread title beside its conversation name in the
  window toolbar, with the follow and latest replies buttons on the right.

### Removed

- Search, New Conversation and Reconnect toolbar buttons. Use the Conversation
  menu and its shortcuts instead. Account status stays in the toolbar.

### Fixed

- With `Group messages by thread` on, replies in threads you do not follow no
  longer mark the thread, its channel, and its team as unread.
- Opening a search result or a pinned message no longer fails in channels
  with active threads.

## [0.3.0] - 2026-12-03

### Added

- View > `Show/Hide Status Bar` toggles the connection status bar.
- Settings > `Always open threads in a new window` opens threads in their own
  window instead of the side panel.
- Settings > `Appearance` switches between System (default), Light, and Dark.
- Settings > Colors sets Light and Dark mode colors for the conversation
  (including the toolbar), the channel list, message bubbles, and your own
  bubbles. Reset Colors restores the defaults.
- Settings > Group messages by thread hides thread replies from channels and moves
  threads with unread replies to the bottom, marked with a green dot. It also
  turns on Collapsed Reply Threads for your account.
- Settings > Show messages in bubbles draws each message in a bubble, with reply
  quotes for channel replies, in channels and threads. Show my messages on the right
  aligns your own bubbles right.
- Settings > Sort channels by name orders sidebar channels alphabetically.
  Direct messages stay sorted by recent activity.
- Up Arrow in an empty composer opens your latest message for editing.
- Thread panels and windows are titled with the root message text, shortened to
  its first sentence when long.

### Fixed

- The app no longer crashes when the internet connection drops or becomes unstable.
- The send-shortcut hint under the composer no longer flickers while typing.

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
