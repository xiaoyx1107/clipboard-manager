#!/bin/zsh
# Builds ClipDeck with SwiftPM and packages a runnable ClipDeck.app (ad-hoc signed).
# Usage: Scripts/build-app.sh [debug|release]   (default: release)
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG="${1:-release}"

echo "==> swift build -c $CONFIG"
# --disable-sandbox: nested sandbox-exec is not permitted in some build environments.
swift build -c "$CONFIG" --disable-sandbox

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path --disable-sandbox)"
APP="ClipDeck.app"

# Only ever replaces our own build product in this directory.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/ClipDeck" "$APP/Contents/MacOS/ClipDeck"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature for local runs; use a Developer ID profile for distribution.
codesign --force --sign - "$APP" >/dev/null

echo "==> Done: $(pwd)/$APP"
echo "    Run with: open $(pwd)/$APP"
