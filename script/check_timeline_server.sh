#!/usr/bin/env bash
# Read-only timeline acceptance against the existing local Compose account.
set -euo pipefail
set +x
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
if [[ -f .env ]]; then
  set -a
  source .env
  set +a
fi
export TEST_RUNNER_MATTERMAC_LOCAL_TIMELINE=1
export TEST_RUNNER_MATTERMOST_TEST_USERNAME="${MATTERMOST_TEST_USERNAME:-${MATTERMOST_TEST_EMAIL:-}}"
export TEST_RUNNER_MATTERMOST_TEST_PASSWORD="${MATTERMOST_TEST_PASSWORD:-}"
if [[ -n "${MATTERMOST_TEST_TOTP_SECRET:-}" ]]; then
  TEST_RUNNER_MATTERMOST_TEST_MFA_CODE="$(rtk proxy oathtool --base32 --totp "$MATTERMOST_TEST_TOTP_SECRET")"
else
  TEST_RUNNER_MATTERMOST_TEST_MFA_CODE="${MATTERMOST_TEST_MFA_CODE:-}"
fi
export TEST_RUNNER_MATTERMOST_TEST_MFA_CODE
# Only this acceptance host disables sandboxing to keep its disposable cache under project tmp.
# Normal app builds and the standard hosted tests retain sandboxing.
rtk proxy xcodebuild -project Mattermac.xcodeproj -scheme Mattermac \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath tmp/TimelineTestDerivedData ENABLE_HARDENED_RUNTIME=NO ENABLE_APP_SANDBOX=NO \
  '-only-testing:MattermacTests/localComposeCachedStartupTimeline()' test
