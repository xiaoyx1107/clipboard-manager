#!/bin/zsh
# Builds and signs ClipDeck.app. The release script can supply a universal binary.
# Usage: Scripts/build-app.sh [debug|release]   (default: release)
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG="${1:-release}"

BINARY="${CLIPDECK_EXECUTABLE:-}"
if [[ -z "$BINARY" ]]; then
    echo "==> swift build -c $CONFIG"
    # Nested sandbox-exec is unavailable in some local build environments.
    swift build -c "$CONFIG" --disable-sandbox
    BINARY="$(swift build -c "$CONFIG" --show-bin-path --disable-sandbox)/ClipDeck"
fi
APP="${CLIPDECK_APP_DIRECTORY:-$PWD}/ClipDeck.app"

# Only ever replaces our own build product in this directory.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/ClipDeck"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [[ -n "${CLIPDECK_VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "$CLIPDECK_VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "${CLIPDECK_BUILD_NUMBER:-}" ]]; then
    plutil -replace CFBundleVersion -string "$CLIPDECK_BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

identity="${CLIPDECK_SIGNING_IDENTITY:--}"
sign_args=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then
    sign_args+=(--options runtime --timestamp)
fi
if [[ -n "${CLIPDECK_SIGNING_KEYCHAIN:-}" ]]; then
    sign_args+=(--keychain "$CLIPDECK_SIGNING_KEYCHAIN")
fi
codesign "${sign_args[@]}" "$APP"
codesign --verify --strict "$APP"

echo "==> Done: $APP"
echo "    Run with: open \"$APP\""
