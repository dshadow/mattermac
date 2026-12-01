# Message formatting

Channels, direct/group messages and thread replies share the native SwiftUI
`MessageTextView`. It supports bold, italic, strikethrough, inline code, links,
headings, blockquotes, ordered/unordered lists, fenced code, pipe tables, Unicode
emoji and `:shortcode:` emoji. `@mentions` (including broadcast mentions) and
`~channel-name` references receive emphasis. They do not perform directory lookups
or navigate when clicked.

The block parser and Foundation inline Markdown run on a background task when
message text changes. Rendering retains only row-local prepared values; there is
no global message-content cache. Canceled tasks cannot publish into reused rows.
Messages above 128 KiB render as literal text. More than 512 blocks fall back to
one text block. Tables support 2–16 columns and 100 body rows, escaped pipes and
pipes inside inline code. Tables and code scroll horizontally in narrow panes.
Complex nested/multiline list structures, nested blockquotes, table alignment,
reference-style links and complete CommonMark/Mattermost parity are outside this
small renderer. Unsupported/malformed syntax stays readable without executing it.

Backtick and tilde fences retain language identifiers, accept longer closing
fences, and treat an unclosed fence as code through the end of the message.
Swift, JavaScript/TypeScript, JSON, Python, shell, Go, Rust, C/C++, Java, SQL and CSS
identifiers enable lightweight lexical highlighting for comments, strings,
keywords and numbers. This is not a language parser. Unknown identifiers render
plain monospace code. Highlighting falls back to plain text above 64 KiB or
8,192 tokens. Code never expands emoji or mentions.

Standard aliases use bundled [GitHub gemoji v4.1.0 data](https://github.com/github/gemoji/tree/v4.1.0),
plus every Mattermost 11.7 short name (Mattermost wins where the two disagree) and
skin-tone modifiers. Only the alias/Unicode mapping is
retained, in `MattermacCore/Resources/emoji.json`; its MIT license ships beside it.
`emoji-categories.json` keeps each glyph's primary alias grouped by gemoji category, in
Unicode order and Mattermost picker group order, for the reaction picker.
There is no new executable package dependency. Existing Unicode emoji pass through.

Custom emoji use authenticated `POST /api/v4/emoji/names` with an array of names,
then `GET /api/v4/emoji/{id}/image`. Contracts checked against
[Mattermost 11.7.11 API source](https://github.com/mattermost/mattermost/blob/v11.7.11/server/channels/api4/emoji.go).
Only unresolved aliases in prose are requested; code and link labels remain
literal. Each visible-row request resolves up to 16 distinct names, with at most
64 names in flight. Cache holds up to 64 compressed images/4 MiB and 128 negative
results, in memory only, until eviction or session stop. Images above 1 MiB or
unsupported MIME types are rejected after transport receipt. The shared HTTP
transport currently buffers a response before this size check. ImageIO produces
at most a 40-pixel thumbnail displayed at 18 points; GIFs use their first frame.
Unavailable/disabled custom emoji keep their aliases. A new sign-in retries
negative results. No disk emoji cache or message-content logging is added.

Logout/session stop clears the cache; generation fences reject old-account
responses. Requests use the existing ephemeral authenticated transport, system TLS
trust and redirect blocking. Emoji names are sent in request bodies; image IDs
are validated before URL construction. This adds no external service, analytics
or persistent personal-data store. Existing message retention and logout cleanup
still apply.

Explicit and detected links accept HTTP/HTTPS URLs with hosts and mailto links.
Credential-bearing and unsupported schemes are rejected. Opening uses a user
click and the system default handler. No raw HTML/JavaScript execution, WebView,
automatic link previews or remote Markdown image fetches occur.

Validation uses synthetic fixtures only: parser/inline/highlighting tests,
authenticated emoji request contracts, negative caching, memory eviction,
oversized image rejection and late responses after account replacement. A hosted
native rendering test exercises light/dark appearance and 320/640-point panes.
Optional fixture PNGs require an isolated synthetic test build with
`TEST_RUNNER_MATTERMAC_FORMATTING_SNAPSHOT=1`, `ENABLE_APP_SANDBOX=NO` and
`ENABLE_HARDENED_RUNTIME=NO`, using `tmp/phase12/SnapshotDerivedData`. The ordinary
sandboxed app cannot write these project files; its build settings are unchanged.
Outputs go to `tmp/phase12/`. No production posts or account data are captured. Live custom emoji
interoperability, full VoiceOver/browser-click usability and Release/Instruments
performance remain manual validation gates.

## Message attachments

Webhook and integration posts may carry Slack-compatible `props.attachments`. Each card
renders its pretext, author, title, text, fields (short fields pair two per row) and footer
with the same Markdown renderer as message bodies, beside a colour bar (`good`, `warning`,
`danger` or `#rgb`/`#rrggbb`). Author and title links follow the normal link rules.
Decoding is lenient and bounded (20 cards, 50 fields, 16 KiB per string); malformed entries
are skipped. Remote images (`author_icon`, `image_url`, `thumb_url`, `footer_icon`) are
never fetched, and interactive buttons and menus are not shown.
