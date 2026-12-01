# Local signing and upgrade verification

Debug and Release use manual signing with the locally created self-signed identity
`Mattermac Local` (including the macOS-specific build setting). No Apple Developer
account is required. Preserve this certificate and its private key across builds;
back up the identity securely outside the repository. The bundle identifier
`io.github.dshadow.mattermac` must stay stable. App Sandbox and hardened runtime
remain enabled. No custom Keychain access groups are needed for this local setup.

Debug sets `ENABLE_DEBUG_DYLIB = NO`: the default split debug executable fails
library validation when loading its helper dylib with this self-signed identity
(no Apple Team ID). This keeps hardened runtime enabled without adding a library
validation exception. The normal executable remains debuggable; Xcode's helper
dylib/preview workflow is unavailable with this setting.

`script/check.sh` uses `ENABLE_HARDENED_RUNTIME=NO` only for its hosted XCTest
build: Xcode injects ad hoc package frameworks that otherwise fail library
validation in a self-signed host. Test products live in `tmp/TestDerivedData`.
Normal Debug/Release app builds and the continuity probe retain hardened runtime.

## Verified local rebuild and upgrade (2026-11-01)

- Environment: Apple Silicon, macOS 27.0.1, Xcode 27.0 (27A266a), Swift 6.4.
- Required `script/check.sh` passed: strict formatting, package and hosted tests,
  normal Release build and whitespace checks. The tested Release bundle also
  passed `codesign --verify --deep --strict`.
- Signer certificate SHA-1 fingerprint: `B9BD7FC481952DCFB38646584A947F798CF63C09`.
  This public identifier is not a private key.
- Designated requirement for all three builds:
  `identifier "io.github.dshadow.mattermac" and certificate leaf = H"b9bd7fc481952dcfb38646584a947f798cf63c09"`.
- A sandboxed Debug 0.1.0 (build 1) app created and read a synthetic generic password.
  After exit, the probe's source revision changed from `baseline` to `rebuilt`.
  A rebuilt Debug app read the exact original value without recreating the item.
- Release 0.1.1 (build 2, supplied as build arguments only) replaced Debug at the
  same project-local installation path, `tmp/keychain-continuity/Mattermac.app`.
  It read the original value, deleted only that test item, then confirmed absence.
- Code hashes changed: baseline `5722d531429969c261d7ad93fce566545040852d`,
  rebuilt Debug `8a4ef3c5d3580f9186a0bcae3afaaefe20a929db`,
  Release `ad000da75f8d6b3e3f53224a4cb5824c3aaaf9bf`.
- App Sandbox, outbound networking and hardened runtime were present in the
  inspected Release signature. No ACL repair or item recreation was performed.
- Run ID: `8E5E5CB6-6176-446B-A47C-7F4BCA259A60`. Sanitized local build/probe logs
  are under ignored `tmp/keychain-continuity/`. The initial failed launch diagnostic
  is retained in `create-error.log`; the subsequent baseline create passed.

The probe uses `SecItem` APIs against the macOS file-based Keychain, with
`LAContext.interactionNotAllowed = true`. Its fixed test-only service and unique
UUID account isolate it from future account credentials. It never logs item values.
This original gate verified that API/backend and signer combination. The actual
authentication implementation was subsequently verified below. The data
protection Keychain remains outside this local-signing approach.

## Actual session-store continuity (2026-11-01)

Phase 3 repeated the gate using `KeychainSessionStore`, including its Codable
server/user ID/token record and normal read/update/delete paths. The opt-in
`--session-store-continuity-probe ACTION UUID` app argument selects an isolated
`.session-probe` service and UUID account; normal login uses `.session` and
`active-session`. No real account credentials were accessed or modified.

- Run ID: `E17A32F9-775A-4572-9BA2-0ECE7030E894`.
- Debug 0.1.0 created and read the synthetic credential using revision
  `phase3-baseline`.
- Source marker changed to `phase3-rebuilt`; rebuilt Debug read the original
  credential without recreation or ACL changes.
- Release 0.1.1 (build 2, command-line overrides only) replaced Debug at
  `tmp/phase3-keychain/Mattermac.app` and read the same credential.
- Release updated the item through `SecItemUpdate`, verified its value, deleted
  it and confirmed absence. Each action emitted its own success marker.
- Signer and designated requirement remained `Mattermac Local` and the
  certificate fingerprint recorded above. Strict deep signature verification,
  App Sandbox and hardened runtime checks passed. Release code hash:
  `39ff1247f9977599480cd7af3094316f94e62894`.
- Sanitized evidence: `tmp/phase3-keychain/create.log`, `rebuilt.log`,
  `upgrade.log`, `update.log`, `delete.log` and `upgrade-build.log`. All synthetic
  Keychain items from this gate were removed. Temporary app bundles remain
  project-local, ignored artifacts.

To repeat against the actual implementation, follow the sequence below with
`--session-store-continuity-probe` and change `revision` in
`SessionStoreContinuityProbe.swift`. The separate original probe remains
available for low-level signing diagnostics.

## Repeating the gate

1. Select a trusted code-signing identity and use it for both configurations via
   Xcode build settings or `CODE_SIGN_IDENTITY` build argument. Record its public
   certificate fingerprint and designated requirement, never its private key.
2. Inspect the built app using `codesign -dvvv --entitlements - PATH`
   and `codesign -d -r- PATH`. Confirm bundle ID, signer and intended
   sandbox entitlements. Avoid introducing shared Keychain groups without need.
3. Build and stage the signed app at one fixed path. Generate a new UUID with
   `uuidgen`. Launch via `open -n -W` with unique `--stdout`
   and `--stderr` log paths, followed by the app path and
   `--args --keychain-continuity-probe create UUID`. Check for `create passed`.
   The opt-in probe runs inside the app process and exits before showing a window.
   Never use a real server token.
4. Quit, change source, rebuild with the same certificate, replace the app at the
   same installation location, then verify the app can read the exact value
   without repairing ACLs or recreating the item. Change `revision` in
   `KeychainContinuityProbe.swift` before rebuilding. Replace the staged bundle
   and launch with the same UUID and action `verify`; check for `verify passed`.
5. Repeat with an incremented app version and the source-build installation flow,
   including Debug to Release if that is a supported upgrade path. Record build
   revisions, OS, signer fingerprint, installation steps and read status.
6. Launch with action `delete` and the same UUID; check for `delete passed`, which
   includes an absence check. On any interrupted run, retain its UUID and use this
   action for cleanup. Repeat this gate when changing signer, Keychain backend,
   credential implementation, installation flow, or credential sharing.

`open -W` does not propagate the app's exit status: require the expected success
line in each fresh log. Never accept a successful launcher exit alone.
Command-line `security` access is not a substitute for reads from the signed app.
Only local source builds are in scope; public binary distribution is not planned.
