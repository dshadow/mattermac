# macOS integration

Mattermac uses a single SwiftUI `Window` scene, retaining native titlebar controls,
resizing, minimize, zoom, full screen and system restoration. The Window menu can
reopen the main window after closing it; notifications open that same scene.
The application delegate explicitly keeps the process running after window close,
so realtime notifications continue until Quit.
Multiple conversation windows are deferred: account, selection and thread state
currently have one owner and must not compete across windows.

| Action | Shortcut |
| --- | --- |
| Find joined channel/conversation in current team | Shift-Command-F |
| Message search (current conversation or thread window) | Command-F |
| Next/previous conversation | Option-Command-Down/Up |
| Focus teams/channels | Option-Command-1/2 |
| New direct/group conversation | Shift-Command-N |
| Send from focused message editor | Command-Return |
| Edit own latest message in this channel or thread | Up Arrow in empty editor |
| Insert newline | Shift-Return |
| Settings | Command-comma |

Channel filtering includes direct/group conversations across teams, matches channel
names and displayed conversation titles, and makes no network requests. Return opens
the first match and closes the filter; Escape clears and closes it. The filter field
stays hidden until Shift-Command-F and closes when it loses focus while empty.
Changing teams clears the filter. Conversation cycling follows the complete grouped
sidebar order, including conversations hidden by the filter.

The native NSTextView editor provides selection, copy/paste, undo/redo, spelling and
context menus. Command-Return is handled by the receiving editor, preventing a channel
composer from sending when the user types in a thread. Marked IME text and disabled
editors do not submit. Return-to-send is configurable in Settings. File drops and
image paste reuse the existing attachment flow; ordinary text uses the native text
system. Message text supports selection; message context menus offer copy, threads
and permitted edit/delete actions.

The Settings scene owns composition, notifications and cache retention preferences.
About Mattermac uses the standard AppKit About panel with bundle version, icon and
MIT license credit. System colors and tint follow appearance and accent preferences;
the native editor uses semantic text/caret colors and a transparent background.
Settings > Colors holds one sRGB color per Light and Dark mode for four roles
(`ChatColorRole`), stored as `#RRGGBB`; malformed values fall back to the built-in
colors. Conversation paints the channel and thread panes and the window toolbar;
Channel list paints the sidebar (team rail and channel list share one column, with
account status and the sidebar toggle in its toolbar section); Message
bubbles paints other people's bubbles and the composer field; My message bubbles
paints your own. Optional bubble mode draws each non-system message in a rounded
bubble with the time inside; the last bubble of an author run gets a tail and the
avatar. Your own messages, unless turned off, align right
without an avatar. Channel replies quote their loaded thread root. Bubble actions
appear on hover, or stay visible when the thread has replies.
Sidebars, search, message editors, attachments, reactions and thread controls expose
native accessibility elements and labels. Grouped messages retain author and date
in their accessibility metadata. Native controls retain keyboard focus and actions.

App-wide NSWorkspace observers suspend realtime work on sleep and resume recovery
on wake. Network path monitoring gates reconnect until connectivity returns. Drafts
are flushed before quit; a failed save keeps the application open.

Validation combines hosted editor regression tests, existing light/dark rendering
tests, core sleep/network recovery tests and a signed launch check. Manual acceptance
still required: actual VoiceOver navigation, system accent/contrast preferences,
hardware sleep/wake and full-screen/restoration across displays. No new memory
measurement or complete accessibility certification is claimed.

Platform references: [SwiftUI Window](https://developer.apple.com/documentation/swiftui/window)
and [NSTextView](https://developer.apple.com/documentation/appkit/nstextview).
