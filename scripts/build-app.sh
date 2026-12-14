#!/usr/bin/env bash
# Builds Freefall.app into ./dist.
#
# macOS ties privacy permissions (Accessibility, Screen Recording, Microphone)
# to the app's code signature. An ad-hoc signature changes on every build, so
# you'd have to grant permissions again after each rebuild. To avoid that, sign
# with a stable identity:  SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" scripts/build-app.sh
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG="${CONFIG:-release}"
APP="dist/Freefall.app"

swift build -c "$CONFIG" --product Freefall
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Freefall"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Freefall"
cp Resources/Info.plist "$APP/Contents/Info.plist"

codesign --force --options runtime --entitlements Resources/Freefall.entitlements \
  --sign "${SIGN_IDENTITY:--}" "$APP"

echo "Built $APP"
echo "Run it with:  open $APP"
