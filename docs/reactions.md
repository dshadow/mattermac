# Reactions

Channel, direct/group conversation and thread rows group reactions by emoji name.
Each chip shows the emoji and number of distinct reacting users. Your reactions
use the accent background and expose an accessible “You reacted” value. Click a
chip to add your reaction, or remove it if you already reacted. The smile button
opens the native picker. System/deleted posts cannot be reacted to.
Chips stay compact in a horizontal strip; scroll horizontally when they overflow.

The picker offers common emoji and a name filter over the bundled standard aliases
(up to 100 matches). After two characters and a 300 ms debounce it also searches
server custom emoji (up to 200 matches). Refine the name to narrow results.
Custom images use authenticated server endpoints and the existing 64-image/4 MiB
memory cache; missing/deleted/disabled custom emoji retain their names. Standard
emoji remain selectable if custom search is unavailable. Images display their
first frame. There is no upload or emoji-management UI.

## Synchronization and failures

`ReactionSession` sends only the authenticated user's identity. It serializes
actions per post, caps concurrent posts at 32, and publishes confirmed writes
through the account-owned realtime/persistence path. Duplicate socket echoes are
set operations. Socket observations supersede delayed HTTP acknowledgements.
Errors leave the confirmed state intact and show a row notice; uncertain writes
never replay automatically. Reconnect before retrying an uncertain action.
Controls are disabled while disconnected or while that post has a pending action.
HTTP 401 expires the session; forbidden writes show a failure without discarding
the conversation. Session/connection changes fence old completions and clear
action notices. No reaction content or account identifiers enter HTTP logs.

The synchronization coordinator applies live reaction events to the channel
window; the shared thread session also consumes events for its root and replies.
Latest and older pages recover reaction baselines for posts marked
`has_reactions`, with at most four concurrent requests and 2,000 reactions per
response/page. Event overlays prevent delayed history from restoring a removed
reaction, including events received before an incoming post becomes visible.
Sets are trimmed to retained posts. Reconnect refreshes the latest channel and
open thread, replacing missed additions/removals. Reaction recovery failure is
visible as a history/thread or connection failure and can be retried.

The selected channel's existing disposable cache retains reaction snapshots under
the existing retention/logout rules. Thread and older-page reaction snapshots are
memory-only and refetched. No new persistent store, third-party dependency,
external service or tracking is introduced. There is no polling.

## API compatibility

Contracts checked against Mattermost 11.7 API source and exercised on local
Compose 11.9.1:

- `POST /api/v4/reactions`: `user_id`, `post_id`, `emoji_name`.
- `DELETE /api/v4/users/{user_id}/posts/{post_id}/reactions/{emoji_name}`.
- `GET /api/v4/posts/{post_id}/reactions`: nullable empty lists tolerated.
- `POST /api/v4/emoji/search`: `term`; at most 200 results.
- Existing custom-name lookup and image endpoints remain authenticated.

Safe path components permit ASCII letters/digits and `+`, `-`, `_` for standard
and custom emoji names. Separators, percent escapes and traversal remain rejected.
The local custom-emoji creation endpoint returned HTTP 200 despite the API spec
listing 201; the acceptance fixture accepts successful 2xx responses.

Sources: [reaction API](https://github.com/mattermost/mattermost/blob/v11.7.1/api/v4/source/reactions.yaml),
[emoji API](https://github.com/mattermost/mattermost/blob/v11.7.1/api/v4/source/emoji.yaml).

## Validation

`script/check.sh` covers strict formatting, package tests, hosted native light/dark
rendering (including custom-image pixels), Release build and whitespace checks.
Reaction regressions cover grouped counts, own identity, methods/subpaths, write
failure without retries, duplicate suppression, stale account completions, socket
precedence, history overlays, deletion cleanup and thread/reconnect recovery.

Run `bash script/check_reactions_server.sh` for opt-in loopback acceptance using
the existing `.env` test credentials. It creates a private synthetic channel,
root/reply, reactions and custom emoji. Two realtime sessions plus a separate REST
caller exercise live changes and missed-event reconciliation; cleanup deletes
authored fixtures, archives the channel and revokes the test token. It never
targets production. Ordinary tests skip this fixture.

Optional hosted screenshot output uses `TEST_RUNNER_MATTERMAC_REACTIONS_SNAPSHOT=1`
with `ENABLE_APP_SANDBOX=NO`, `ENABLE_HARDENED_RUNTIME=NO` and isolated
`tmp/phase13/SnapshotDerivedData`. PNGs go to `tmp/phase13/` and contain synthetic
content only. Normal app signing/sandbox settings remain unchanged.

Full VoiceOver/keyboard usability, official-client visual comparison, production
custom-emoji policies and Release/Instruments performance remain manual gates.
