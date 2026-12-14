#!/usr/bin/env bash
# Builds Freefall.app into ./dist.
#
# macOS ties privacy permissions (Accessibility, Screen Recording, Microphone)
# to the app's code signature. An ad-hoc signature changes on every build, so
# permissions would have to be granted again after each rebuild. The script
# therefore signs with your Apple Development certificate when one is installed
# (any free Apple ID set up in Xcode has one), and falls back to ad hoc otherwise.
# Pick a specific identity with:  SIGN_IDENTITY="Apple Development: …" scripts/build-app.sh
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
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="-"
  echo "warning: no Apple Development certificate found; signing ad hoc."
  echo "         macOS will ask for permissions again after every rebuild."
fi

codesign --force --options runtime --entitlements Resources/Freefall.entitlements \
  --sign "$SIGN_IDENTITY" "$APP"

echo "Built $APP"
echo "Run it with:  open $APP"
