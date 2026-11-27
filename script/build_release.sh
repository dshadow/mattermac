#!/usr/bin/env bash
# Build the Release app into tmp/Release and verify its signature and runtime flags.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
DERIVED="tmp/ReleaseDerivedData"
rtk proxy xcodebuild -project Mattermac.xcodeproj -scheme Mattermac \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" build
APP="$ROOT_DIR/$DERIVED/Build/Products/Release/Mattermac.app"
rtk proxy codesign --verify --strict --verbose=2 "$APP"
rtk proxy codesign -dv "$APP" 2>&1 | rtk proxy rg 'Identifier|flags|Authority|TeamIdentifier'
rtk proxy codesign -d --entitlements - "$APP" 2>/dev/null
rtk proxy lipo -archs "$APP/Contents/MacOS/Mattermac"
rtk proxy defaults read "$APP/Contents/Info" CFBundleShortVersionString
echo "$APP"
