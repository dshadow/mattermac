#!/usr/bin/env bash
# Build the Release app into tmp/Release and verify its signature and runtime flags.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
DERIVED="tmp/ReleaseDerivedData"
xcodebuild -project Mattermac.xcodeproj -scheme Mattermac \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" build
APP="$ROOT_DIR/$DERIVED/Build/Products/Release/Mattermac.app"
codesign --verify --strict --verbose=2 "$APP"
codesign -dv "$APP" 2>&1 | rg 'Identifier|flags|Authority|TeamIdentifier'
codesign -d --entitlements - "$APP" 2>/dev/null
lipo -archs "$APP/Contents/MacOS/Mattermac"
defaults read "$APP/Contents/Info" CFBundleShortVersionString
echo "$APP"
