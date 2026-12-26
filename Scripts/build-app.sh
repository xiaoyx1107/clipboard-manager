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
if [[ -n "${CLIPDECK_RELEASE_VERSION:-}" ]]; then
    plutil -replace ClipDeckReleaseVersion -string "$CLIPDECK_RELEASE_VERSION" "$APP/Contents/Info.plist"
elif [[ -n "${CLIPDECK_VERSION:-}" ]]; then
    plutil -replace ClipDeckReleaseVersion -string "$CLIPDECK_VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "${CLIPDECK_BUILD_NUMBER:-}" ]]; then
    plutil -replace CFBundleVersion -string "$CLIPDECK_BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

identity="${CLIPDECK_SIGNING_IDENTITY:-}"
local_identity="${CLIPDECK_LOCAL_IDENTITY:-ClipDeck Local Signing}"
if [[ -z "$identity" ]]; then
    # Prefer a stable local identity: ad-hoc builds change the code hash on every
    # rebuild, which silently invalidates the Accessibility (TCC) grant.
    if security find-certificate -c "$local_identity" >/dev/null 2>&1; then
        identity="$local_identity"
    else
        identity="-"
        echo "warning: ad-hoc signing. Accessibility permission will need to be re-granted after every rebuild." >&2
        echo "         Run Scripts/setup-local-signing.sh once to fix this." >&2
    fi
fi
sign_args=(--force --sign "$identity")
# Hardened runtime and secure timestamps are only meaningful for Developer ID builds
# that get notarized; self-signed and ad-hoc builds skip them.
if [[ -n "${CLIPDECK_HARDENED_RUNTIME:-}" || "$identity" == "Developer ID Application:"* ]]; then
    sign_args+=(--options runtime --timestamp)
fi
if [[ -n "${CLIPDECK_SIGNING_KEYCHAIN:-}" ]]; then
    sign_args+=(--keychain "$CLIPDECK_SIGNING_KEYCHAIN")
fi
echo "==> Signing $APP"
codesign "${sign_args[@]}" "$APP"
echo "==> Verifying $APP"
codesign --verify --strict "$APP"

echo "==> Done: $APP"
echo "    Run with: open \"$APP\""
