#!/bin/bash
# Usage: Scripts/package-release.sh <version tag> <output directory> [SwiftPM options...]
set -euo pipefail
umask 022

tag="${1:-}"
if [[ ! "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*)?$ || -z "${2:-}" ]]; then
    echo "Usage: $0 <vMAJOR.MINOR.PATCH[-prerelease]> <output directory> [SwiftPM options...]" >&2
    exit 1
fi

mkdir -p "$2"
output="$(cd "$2" && pwd)"
shift 2
cd "$(dirname "$0")/.."
tmp_root="${TMPDIR:-/tmp}"
work="$(mktemp -d "${tmp_root%/}/clipdeck-release.XXXXXX")"
keychain=""
original_keychains=()
original_default_keychain=""
cleanup() {
    if [[ ${#original_keychains[@]} -gt 0 ]]; then
        security list-keychains -d user -s "${original_keychains[@]}" >/dev/null 2>&1 || true
    fi
    if [[ -n "$original_default_keychain" ]]; then
        security default-keychain -d user -s "$original_default_keychain" >/dev/null 2>&1 || true
    fi
    if [[ -n "$keychain" ]]; then
        security delete-keychain "$keychain" >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

name="ClipDeck-$tag-macOS"
artifacts=("$name.dmg" "$name.zip" SHA256SUMS)
for file in "${artifacts[@]}"; do
    if [[ -e "$output/$file" || -L "$output/$file" ]]; then
        echo "Release asset already exists: $output/$file" >&2
        exit 1
    fi
done

# Imports a PKCS#12 identity into a throwaway keychain and sets $identity to its
# SHA-1 hash. Usage: import_identity <p12 path> <p12 password> <name pattern>
import_identity() {
    keychain="$work/signing.keychain-db"
    local password line kc
    password="$(openssl rand -hex 24)"

    while IFS= read -r line; do
        kc="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')"
        [[ -n "$kc" ]] && original_keychains+=("$kc")
    done < <(security list-keychains -d user)
    original_default_keychain="$(security default-keychain -d user 2>/dev/null |
        sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//' || true)"

    security create-keychain -p "$password" "$keychain"
    security set-keychain-settings "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    security import "$1" -k "$keychain" -P "$2" -f pkcs12 -A -T /usr/bin/codesign -T /usr/bin/security >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
    # Register the temporary keychain in the user search list (and as default)
    # so codesign on macOS 15+ can resolve the private key during signing.
    if [[ ${#original_keychains[@]} -gt 0 ]]; then
        security list-keychains -d user -s "$keychain" "${original_keychains[@]}"
    else
        security list-keychains -d user -s "$keychain"
    fi
    security default-keychain -d user -s "$keychain"

    # Self-signed certificates are untrusted, so list all identities instead of
    # valid ones only; codesign accepts them by hash.
    identity="$(security find-identity -p codesigning "$keychain" |
        awk -v pattern="$3" '$0 ~ pattern {print $2; exit}')"
}

# Signing modes:
#   developer-id  Apple Developer ID + notarization (opens without warnings).
#   self-signed   Stable certificate from CLIPDECK_SIGNING_CERTIFICATE_*; users approve
#                 the first launch once, and Accessibility grants survive updates.
#   adhoc         No certificate; Accessibility must be re-granted after each update.
identity="-"
signing="adhoc"
if [[ -n "${APPLE_CERTIFICATE_BASE64:-}${APPLE_CERTIFICATE_PASSWORD:-}${APPLE_NOTARY_KEY_BASE64:-}${APPLE_NOTARY_KEY_ID:-}${APPLE_NOTARY_ISSUER_ID:-}" ]]; then
    : "${APPLE_CERTIFICATE_BASE64:?Set the Developer ID Application PKCS#12 certificate}"
    : "${APPLE_CERTIFICATE_PASSWORD:?Set the PKCS#12 password}"
    : "${APPLE_NOTARY_KEY_BASE64:?Set the App Store Connect API key}"
    : "${APPLE_NOTARY_KEY_ID:?Set the App Store Connect API key ID}"
    : "${APPLE_NOTARY_ISSUER_ID:?Set the App Store Connect API issuer ID}"

    (
        umask 077
        printf '%s' "$APPLE_CERTIFICATE_BASE64" | base64 -D > "$work/certificate.p12"
        printf '%s' "$APPLE_NOTARY_KEY_BASE64" | base64 -D > "$work/notary.p8"
    )
    import_identity "$work/certificate.p12" "$APPLE_CERTIFICATE_PASSWORD" '"Developer ID Application:'
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        echo "Expected one valid Developer ID Application identity in the certificate." >&2
        exit 1
    fi
    signing="developer-id"
elif [[ -n "${CLIPDECK_SIGNING_CERTIFICATE_BASE64:-}${CLIPDECK_SIGNING_CERTIFICATE_PASSWORD:-}" ]]; then
    : "${CLIPDECK_SIGNING_CERTIFICATE_BASE64:?Set the self-signed PKCS#12 certificate (Scripts/create-release-certificate.sh)}"
    : "${CLIPDECK_SIGNING_CERTIFICATE_PASSWORD:?Set the self-signed PKCS#12 password}"
    (
        umask 077
        printf '%s' "$CLIPDECK_SIGNING_CERTIFICATE_BASE64" | base64 -D > "$work/certificate.p12"
    )
    import_identity "$work/certificate.p12" "$CLIPDECK_SIGNING_CERTIFICATE_PASSWORD" '"'
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        echo "Expected a code-signing identity in CLIPDECK_SIGNING_CERTIFICATE_BASE64." >&2
        exit 1
    fi
    signing="self-signed"
fi
echo "==> Signing mode: $signing"

minimum_system="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)"
executables=()
for arch in arm64 x86_64; do
    build_args=(-c release --disable-sandbox --triple "$arch-apple-macosx$minimum_system"
        --scratch-path "$work/build-$arch" "$@")
    swift build "${build_args[@]}"
    executables+=("$(swift build "${build_args[@]}" --show-bin-path)/ClipDeck")
done
lipo -create "${executables[@]}" -output "$work/ClipDeck"
lipo "$work/ClipDeck" -verify_arch arm64
lipo "$work/ClipDeck" -verify_arch x86_64

version="${tag#v}"
CLIPDECK_EXECUTABLE="$work/ClipDeck" \
CLIPDECK_APP_DIRECTORY="$work/staging" \
CLIPDECK_VERSION="${version%%-*}" \
CLIPDECK_RELEASE_VERSION="$version" \
CLIPDECK_BUILD_NUMBER="${CLIPDECK_BUILD_NUMBER:-1}" \
CLIPDECK_SIGNING_IDENTITY="$identity" \
CLIPDECK_SIGNING_KEYCHAIN="$keychain" \
CLIPDECK_HARDENED_RUNTIME="$([[ "$signing" == developer-id ]] && echo 1 || true)" \
    Scripts/build-app.sh release
app="$work/staging/ClipDeck.app"

notarize() {
    xcrun notarytool submit "$1" --key "$work/notary.p8" --key-id "$APPLE_NOTARY_KEY_ID" \
        --issuer "$APPLE_NOTARY_ISSUER_ID" --wait --timeout 20m
}
if [[ "$signing" == developer-id ]]; then
    ditto -c -k --sequesterRsrc --keepParent "$app" "$work/notary.zip"
    notarize "$work/notary.zip"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
fi

mkdir "$work/assets"
ditto -c -k --sequesterRsrc --keepParent "$app" "$work/assets/$name.zip"
ln -s /Applications "$work/staging/Applications"
hdiutil create -volname ClipDeck -fs HFS+ -srcfolder "$work/staging" -format UDZO "$work/assets/$name.dmg"
notarized=false
if [[ "$signing" == developer-id ]]; then
    codesign --timestamp --keychain "$keychain" --sign "$identity" "$work/assets/$name.dmg"
    notarize "$work/assets/$name.dmg"
    xcrun stapler staple "$work/assets/$name.dmg"
    xcrun stapler validate "$work/assets/$name.dmg"
    notarized=true
fi
hdiutil verify "$work/assets/$name.dmg" >/dev/null

cd "$work/assets"
shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS
mv "${artifacts[@]}" "$output/"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'notarized=%s\nsigning=%s\n' "$notarized" "$signing" >> "$GITHUB_OUTPUT"
fi
printf 'Release assets written to %s\n' "$output"
