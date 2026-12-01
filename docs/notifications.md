# Notifications

Mattermac requests macOS alert, badge and sound permission after sign-in. Settings
contains an Enable Notifications button and permission/delivery status. If permission
was denied, enable Mattermac in System Settings → Notifications. macOS Focus,
notification styles, sound settings and system policy control final presentation.

Only new authenticated live WebSocket `posted` events are candidates. Server-provided
mention IDs identify mentions; direct and group conversations also notify without an
explicit mention. User `notify_props.desktop` (`all`, `mention`, `none`) applies unless
channel membership supplies a non-default `desktop` override. User/channel
`desktop_sound` controls use of the native default sound. Channel `mark_unread=mention`
is treated as muted and suppresses alerts, sounds and Dock contributions, including
mentions. The user's server `dnd` status suppresses alerts when available. Optional
presence failures do not interrupt messaging.

Own posts, system messages, deleted posts and edit events do not notify. A key active
window showing the latest channel timeline suppresses that conversation, including
replies visible there. A background, closed or minimized window does not suppress
notifications. An open thread with the channel timeline scrolled away may still alert.
Notification presentation rechecks account identity and foreground visibility.

Notification settings refresh with authoritative navigation/read state, including
after reconnect and server preference/membership events. Live candidates wait for a
completed refresh after startup/reconnect/settings invalidation; failed refresh leaves
them waiting. The bounded queue retains at most 100 candidates containing routing IDs
and a mention flag, never message bodies. Deletion drops queued candidates. A bounded
4,096-post ID history prevents duplicate alerts across reconnects and channel changes
within the authenticated session. Recovery/import events do not alert, including posts
missed while disconnected. Continuous heavy traffic can evict older deduplication IDs.

Clicking an alert activates or opens the main window, selects the channel (and its
team through existing workspace alignment), and opens the root thread for replies.
Routing validates current session identity and joined-channel access. Logout/session
expiration cancels queued delivery, clears pending/delivered app notifications and
resets the badge. Late OS submissions are removed after their completion. Old session
notifications cannot open another account's conversation.

The Dock badge sums channel mentions and the larger of unread messages/mentions in
each direct/group conversation, excluding muted channels. It is capped at 9,999 and
updates after authoritative unread refreshes, including reads from other clients.
Importing history does not mark conversations read. App-wide observation keeps the
badge updating while all main windows are closed.

## Privacy and limitations

Notification Center receives only “Mattermac”, generic mention/message text, opaque
post/channel/thread IDs and a random session identifier. No message bodies, sender
names, server addresses, credentials or content logs are added. System-managed
notifications remain until dismissed or session cleanup; macOS owns their storage
and display. No analytics, external notification service or new application database
is introduced.

There is no APNs/background service: no new notifications while fully terminated,
asleep, disconnected or still recovering. Missed messages are recovered silently.
After process restart, old notifications are cleared and old-session clicks are
ignored. Followed-thread subscription policies, custom server sound selections,
email/mobile policies and plugin-specific notification rules are not implemented.
Server mention delivery and desktop overrides cover the supported core workflow;
full official-client notification parity is outside this phase.

## Validation

`NotificationTests` covers mention/DM/group policy, settings overrides, sound,
muting, own/system/deleted/edited posts, visibility, Do Not Disturb, queued deletion,
session cleanup, unread badge counts and reconnect deduplication. Hosted
`NotificationRoutingTests` verifies valid channel/thread clicks and rejects stale
session/unknown-channel routes. The loopback-only direct-message acceptance fixture
also checks real DM notifications, own-post suppression, silent missed-history
recovery and a mentioned thread reply after reconnect. It creates synthetic peers
and removes its synthetic posts/users; it never writes production data.

Manual macOS check: allow permission; background Mattermac; send a DM and a mention
from another account; verify one banner and enabled sound; click to restore the
window/channel/thread. Repeat with the window minimized/closed, muted channel,
desktop notifications disabled, sound disabled, Focus enabled and after sleep/wake.
Confirm the active latest timeline stays quiet and reading clears the Dock badge.
Actual permission dialogs, audible output, Focus and WindowServer presentation need
an interactive signed-app check; automated tests do not claim to validate them.

Contracts: [Apple UserNotifications](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter),
[Mattermost desktop notifications](https://docs.mattermost.com/end-user-guide/preferences/manage-your-desktop-notifications),
[user notification properties](https://github.com/mattermost/mattermost/blob/master/server/public/model/user.go),
[channel notification properties](https://github.com/mattermost/mattermost/blob/master/server/public/model/channel_member.go).
