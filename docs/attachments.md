# Attachments and images

Phase 14 adds attachment rows to channel, DM/group and thread messages. Rows load
authenticated metadata and reduced image thumbnails. Preview opens a native
SwiftUI image sheet using the server preview derivative, downsampled to at most
1,600 pixels. No full original is fetched for timeline display or preview.

Use Attach files, drag files onto the composer/editor, or paste PNG/TIFF clipboard
images. Text paste, IME and existing Return/Command-Return behavior remain native.
Clipboard images are converted off the main actor to a first-frame PNG capped at
4,096 pixels and 32 MiB of input. Files are uploaded sequentially, with byte-based
progress, cancel and explicit retry by choosing/dropping the source again. The
server's `MaxFileSize` and `EnableFileAttachments` are fetched before each upload;
an unavailable configuration blocks upload. At most ten files attach to a post.
Local transfer/cache policy also caps files at 128 MiB. No automatic upload replay.
Cancellation after server acceptance may leave an unattached server file, which
follows Mattermost's own cleanup policy.

Uploaded file IDs are saved with each channel/thread draft and pending send in
the existing durable outgoing store. Old records decode without file IDs. The
composer supports attachment-only messages, waits for uploads before sending and
retains file IDs through failed/unconfirmed sends. Cancel/navigation stops current
uploads; already completed attachments stay in their original draft. Source files
are never modified. Unfinished uploads are not resumed after restart.

Downloads stream through a 64 KiB buffer to private account scratch files, with
declared-length and actual-byte limits. Only validated downloads are exported via
NSSavePanel. Validation checks regular-file status, exact metadata size, executable
signatures, text/PDF headers and image content types through ImageIO. Sanitized
leaf names prevent server paths becoming local export paths. Quarantine metadata
is applied before export. Open uses NSWorkspace only for an explicit allowlist of
common image, PDF, plain text and media extensions with matching MIME types.
Other files can be saved for user inspection. This validation is not a malware scan.

Only downsampled PNG thumbnail/preview derivatives are reused on disk. The existing
account file cache uses private permissions, 30-day configurable inactivity
retention and a 128 MiB quota shared with reserved transfer scratch space. Least
recently used unprotected files are evicted; active reservations cannot be evicted.
Abandoned scratch files are removed during maintenance. A maximum of three image/
file downloads run per composer service; offscreen rows release image data.
Logout clears account bytes and cancels transfers; stale account completions
cannot update UI or the cache. User exports remain at their chosen destinations.
No filenames, content or bearer tokens enter application telemetry. FileVault
remains the existing at-rest protection boundary; no new services or dependencies.

## API and validation

Official [Mattermost file API](https://github.com/mattermost/mattermost-api-reference/blob/master/v4/source/files.yaml)
defines `/files/{id}/info`, `/files/{id}`, `/thumbnail`, `/preview` and raw-body
`POST /files?channel_id=…&filename=…` (available since 4.8). Create-post payloads
carry `file_ids`. All requests retain server subpaths and bearer authentication;
file transport uses ephemeral URLSession, rejects redirects and avoids shared
cookies, credentials and URL caching.

Core tests cover thumbnail bounds/cache reuse, request contracts, upload limits,
cancel/session fences, quota reservations, symlink rejection, content validation
and durable attachment-only sends. Hosted tests exercise native PNG paste and
editor layout in light/dark appearances. The opt-in loopback workflow
`bash script/check_attachments_server.sh` verifies real uploads, metadata,
attachment-only WebSocket delivery, export bytes, clipboard PNG derivatives and
thread file IDs against local Compose Mattermost 11.9.1. Synthetic posts/channels
are retired afterward. Production writes are not part of this workflow.

Remaining manual gates: Finder drag/drop, sandbox save/replace/open interactions,
real screenshot clipboard formats, VoiceOver/keyboard preview usability, official
client visual comparison and representative Release/Instruments memory profiling.
Bounded buffers and image dimensions are tested; no new measured RSS claim is made.
