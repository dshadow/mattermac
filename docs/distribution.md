# Distribution

Mattermac is distributed as source on GitHub. Developer ID signing, notarization and
binary downloads are deferred until an Apple Developer account is available.

## Requirements

Apple Silicon Mac, macOS 27.0+, Xcode 27.0 (Swift 6.4). No third-party packages.

## Reproducible local build

1. Create the `Mattermac Local` self-signed code-signing identity (see
   [signing.md](signing.md)). The project uses it for every build. Keep the same
   identity so Keychain access survives rebuilds.
2. From the repository root run `script/build_release.sh`, or:

   ```sh
   xcodebuild -project Mattermac.xcodeproj -scheme Mattermac -configuration Release \
     -destination 'platform=macOS,arch=arm64' -derivedDataPath tmp/ReleaseDerivedData build
   ```

3. The app is `tmp/ReleaseDerivedData/Build/Products/Release/Mattermac.app`. The
   script also verifies the signature, hardened runtime, architecture and version.

Release builds are arm64 only, sandboxed, with hardened runtime enabled.
Entitlements come from `Configurations/Release.entitlements`; `get-task-allow` is not
injected, so debuggers cannot attach to Release builds.

## Installing

Copy `Mattermac.app` to `/Applications` (or anywhere). A locally built app is not
quarantined and opens normally. Binaries obtained from someone else's build are not
notarized: Gatekeeper blocks them until you allow them in System Settings → Privacy &
Security, or you build from source.

## First sign-in

Enter your server's HTTPS base URL (with any subpath), your Mattermost username or
email and password, and a fresh MFA code if required. SSO browser flows are not
supported yet. See the README and [authentication.md](authentication.md).

## Permissions

| Permission | Why |
|---|---|
| Outgoing network (`network.client`) | Reach your Mattermost server (REST and WebSocket) |
| User-selected files (read/write) | Attach files, save downloads where you choose |
| Keychain (app-owned items) | Session token and account identity; never synced |
| Notifications (runtime prompt) | Mention and direct-message banners, sounds, Dock badge |

No incoming connections, camera, microphone, location, contacts, calendar or
Bluetooth access is requested. Plain HTTP is allowed only for loopback test servers.

## Versioning

Semantic Versioning. `MARKETING_VERSION` is the user-visible version and
`CURRENT_PROJECT_VERSION` is a monotonically increasing build number; update both in
the Mattermac target (Debug and Release) in the same commit. Tag releases `vX.Y.Z`.

## Release checklist

1. Move `CHANGELOG.md` Unreleased entries under the new version and date.
2. Bump versions; run `script/check.sh` and `script/build_release.sh`.
3. Commit, then `git tag -s vX.Y.Z` (or `-a`) and push the tag.
4. Publish a GitHub release with changelog notes (source only for now).

## Rollback

Check out the previous tag and rebuild: `git checkout vX.Y.Z`, then build as above.
The cache is disposable and rebuilt on schema mismatch; durable drafts and unsent
messages are kept in a separate store and are never erased automatically. Do not
downgrade across a Core Data model change without first backing up
`~/Library/Containers/io.github.dshadow.mattermac`. Keep the same signing identity.

## Updates

No update mechanism exists. Users pull and rebuild. An in-app updater (for example
Sparkle) is reconsidered once signed, notarized binaries exist; it would be a new
third-party dependency and needs its own justification.

## Public source hygiene

Tracked files use only example hostnames and synthetic test credentials. Test
secrets come from environment variables; `.env*`, key material and `tmp/` are
ignored. Before publishing, run `script/check_public_source.sh`.

## Open items

- Verify launch on a clean macOS installation (no development tools, fresh user).
- Developer ID signing, notarization, DMG/ZIP: deferred (no Apple Developer account).
