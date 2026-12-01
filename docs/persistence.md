# Local persistence

Phase 5 uses Apple's `NSPersistentContainer` with SQLite, without CloudKit or third-party
packages. `AccountPersistence` implements the authentication lifecycle boundary;
`CacheRepository` and `OutgoingRepository` return immutable values only.

## Store layout and ownership

Application Support contains `Mattermac/Accounts/<SHA256(server + NUL + user)>/`:

- `Cache/store.sqlite`, including SQLite WAL/SHM sidecars: disposable server data.
- `Outgoing/store.sqlite`, including its sidecars: durable drafts and pending sends.
- `Attachments/`: app-owned attachments and thumbnails, keyed by hashed identifiers.

Debug local-server launches use `MattermacLocalTest/Accounts` instead. Account identifiers
are never interpreted as filesystem paths. Directories use mode 0700; store/files use
0600. Credentials remain exclusively in Keychain and process memory. No password, MFA
code or session token field exists in either model. The standard app remains sandboxed.
FileVault is user-controlled; these databases are not independently encrypted, and exported
copies do not inherit an application encryption guarantee.

All container creation, loading, migration, context work, and teardown runs on a private
serial queue. Each transaction owns a private-queue context and uses its scheduling API.
Only value snapshots cross the boundary. Contexts have no undo manager and reset after
each operation. The container's viewContext is unused. Account logout closes owned stores
before deleting their account directory, including sidecars and app-owned files. Closed
repository handles permanently reject further operations.

## Models, migration, and conflict handling

`PersistenceModel` keeps immutable V1 and V2 programmatic schema builders. V2 adds optional
creation metadata; both cache and outgoing stores have tested V1-to-V2 lightweight migration.
Each store has its own model version identity and recovery policy. Future incompatible
durable schema changes require an explicit migration before shipping; unsupported/damaged
durable stores block activation and retain their original files. Never rebuild outgoing data.

Cache load/migration failure rebuilds only `Cache/`, after successfully opening the outgoing
store. The app reports the recovery and preserves unsent work. Explicit cache rebuild uses
the same independent lifecycle. Corrupt payload/write errors fail the unit instead of silently
discarding durable records. Disk-full recovery still needs dedicated fault-injection acceptance.

Phase 18 keeps failed draft edits in account-owned process memory, including edits that delete
text or remove attachments. Composer/session reset cannot discard these edits. Same-account
activation retries their local saves before enabling work; account switching is blocked while
unsaved edits remain. Explicit confirmed logout still discards them. Draft writers serialize
across channel and thread composers, finish accepted writes after session expiry, and drain
before store teardown. Quit waits for these writes and refuses termination after a failed save.
The UI reports unsaved drafts and offers Retry saving. No successful-save claim is made before
the Core Data transaction returns. Failed saves roll back, preserving the last durable version.

SQLite/Core Data own atomic commits and automatic lightweight migration. An interrupted import
cannot commit a new checkpoint separately from its posts. Migration/load failure preserves
durable files and blocks activation; it never falls back to a new empty outgoing store. Records
left sending/submitting/uncertain after termination become delivery-unconfirmed on reopening.
Reconciliation searches for their persisted correlation ID; it never automatically resubmits.
The last successfully saved draft survives restart. An edit held only in memory after a write
failure cannot survive forced termination, power loss, or filesystem failure.

Records have unique `(kind, id)` constraints. Typed kinds cover users, teams, channels, posts,
read state, reactions, selected channel, latest visible window, and synchronization checkpoints.
Post `channelID`/`rootID` encode thread membership without managed-object relationships that
could retain whole histories. Indexes cover timeline, thread, and retention predicates.

Merge policy is an owned `NSMergePolicy(.errorMergePolicyType)`, never generic overwrite.
The serialized writer explicitly fetches/upserts identifiers. Larger `update_at` wins;
existing values win ties. Deletion markers dominate all later stale imports and omit message
payloads. A post synchronization unit saves revisions, tombstones, latest-window identifiers,
reaction baseline and checkpoint together; failures roll back that unit. UUID checkpoints
denote completed local imports, not a Mattermost server replay cursor. REST recovery commits
before publishing the UI snapshot/checkpoint; socket mutations commit before display.

REST tickets retain a local mutation sequence. Authoritative latest-page imports preserve
concurrent live edits/deletions/reactions. Missing posts within the previous visible window
become tombstones when absence is authoritative. A full 200-post page can displace older
posts without deleting them. Latest-window identifiers keep historical cache entries from
reappearing as current messages after recovery. Older historical deletions are reconciled
when that history is fetched in the future history feature; the current app recovers only
its latest 200 posts.

Pagination orders by `(create_at, id)` descending and uses a strict tuple cursor, never offsets.
Fetch limits clamp to 200; identical timestamps remain deterministic. Threads use the same
ordering. Each UI snapshot retains at most 200 posts; inactive snapshots are released.
`BoundedMemoryCache` provides cost-based LRU eviction, a 32 MiB default ceiling and 256-entry
ceiling. Image consumers must supply decoded bitmap cost. No image UI is implemented yet.

Permission-invalidating events cancel and join concurrent imports, clear the visible window,
and purge disposable channel/team/file caches before recovering memberships. Because event
payloads vary, user/team removal events conservatively invalidate all channel caches. HTTP 403
uses the same path. Complete REST memberships purge channels no longer joined. These purges
and age eviction use idempotent batches of at most 200 object IDs, merge deletions into the
owning context, then discard that context. Maintenance batches commit independently; they
are never mixed into an atomic post/checkpoint transaction.

## Retention and unsent work

Settings controls 1–365 days, default 30. Startup and hourly active-window maintenance evict
inactive channels by last content access, including their posts, tombstones, read state,
reactions and checkpoints. Membership refresh does not refresh message-cache age. The selected
channel is protected while active. Expired profile/team metadata is also removed. Accessed
attachment files refresh their timestamp; protected in-progress downloads survive eviction.
Disk quotas remain deferred. SQLite deletion may retain free pages and WAL allocation.
Settings reports record count and allocated SQLite/sidecar bytes; repository metrics also
report apparent file bytes.

Drafts and outgoing records live outside all disposable retention/reset paths. Each record has
a stable local UUID, channel/root, text, creation time and explicit state: draft, queued,
submitting, uncertain, sent or failed. Session expiry pauses mutations while preserving records.
Reauthentication opens the same account stores without replaying pending work. Future sending
must reconcile submitting/uncertain server outcomes before retrying; Phase 5 never sends them.
Logout conservatively requires unsent confirmation while loading or saving durable work.
Confirmed logout removes the entire app-owned account directory; user exports remain untouched.
Composer/send UI and network reconciliation belong to subsequent phases.

Previously opened content appears after saved-session identity verification and before channel
REST/WebSocket recovery. Existing authentication policy still blocks startup content when the
saved session cannot be verified; this phase does not enable offline authentication.

## Validation and performance

Synthetic tests cover SQLite restart, thread/read-state snapshots, same-timestamp pagination,
stale edits/deletes, atomic rollback, both store migrations, corrupt-cache recovery with preserved
draft/pending records, damaged durable-store refusal, revoked membership cleanup, closed-handle
fencing, file protection, LRU eviction, displaced history and offline realtime cache restore.
Deliberately corrupt SQLite fixtures emit expected Core Data diagnostics containing only synthetic
test paths. No production credentials/content or message writes are used.

Phase 18 adds a real context-save validation failure followed by store reopen, failed draft
save/delete recovery across session reset, account-switch fencing and submission cancellation
without caller cooperation. Network tests cover DNS/TLS error codes and server retry deadlines.
These tests validate recovery paths, not physical storage hardware guarantees.

Before production readiness, use synthetic content and a disposable test volume to verify full
disk behavior and force termination during V1 migration, an import, and an unconfirmed send.
Keep the original store and all WAL/SHM sidecars together. On relaunch, expect the last committed
draft/checkpoint or a preserved-store activation error, and no automatic message resubmission.
Never fill the normal user volume or corrupt the user's live account stores for this check.

Opt-in repository benchmark:

```sh
MATTERMAC_PERSISTENCE_BENCHMARK=1 swift test --package-path Packages/MattermacCore --scratch-path tmp/PackageBuild -Xswiftc -warnings-as-errors --filter boundedPersistenceBenchmark
```

Initial run, 2026-11-01: MacBookPro18,3, 16 GiB RAM, macOS 27.0.1 (26A434), Xcode 27/Swift 6.4;
Debug Swift Testing process, synthetic local SQLite only, no server/network. Dataset: five
channels, 10,000 posts with approximately 1 KB text each, 100 sequential channel snapshots.
Final run evidence: `tmp/phase5-benchmark.log`; prior run: `tmp/phase5-benchmark-run2.log`.
Measurements use `TASK_VM_INFO.phys_footprint`,
not virtual address size. Record count and apparent/allocated store bytes distinguish logical
eviction from immediate physical shrinkage.

| Measurement | Final run | Prior run |
| --- | --- | --- |
| Import 10,000 posts | 9.33 s | 9.44 s |
| Cached switch median / worst | 3.40 / 11.35 ms | 3.52 / 23.13 ms |
| Footprint before / after import | 10.19 / 13.91 MB | 10.29 / 13.63 MB |
| Footprint after each 20 switches | 13.99, 13.99, 13.99, 13.99, 14.04 MB | 13.91, 13.91, 13.98, 13.98, 14.01 MB |
| Footprint after eviction | 14.47 MB | 14.50 MB |
| Logical records before / after eviction | 10,015 / 1 | 10,015 / 1 |
| Apparent bytes before / after eviction | 17,754,496 / 17,160,568 | 17,729,992 / 16,847,472 |
| Allocated bytes before / after eviction | 18,976,768 / 17,453,056 | 18,976,768 / 17,465,344 |

Memory uses decimal MB. The remaining record stores selected-channel identity. Allocation
stays above the initial 102,400 bytes because deleting SQLite rows does not force compaction.
Both runs retain bounded snapshots while disk data grows; switching footprint reaches a
plateau. Final validation passed strict formatting, 81 package tests (two opt-in cases skipped),
two hosted tests and a signed Release build. Debug local-test launch also passed.

This benchmark isolates repository memory and fetch latency. It does not establish Release app
idle/normal/heavy memory, SwiftUI scrolling, cold launch, sustained daily use or Instruments leak
acceptance. Those remain Phase 19/20 gates.

API references: [Core Data merge policies](https://developer.apple.com/documentation/coredata/nsmergepolicy),
[lightweight migration](https://developer.apple.com/documentation/coredata/using-lightweight-migration).
