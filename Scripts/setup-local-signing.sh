#!/bin/zsh
# Creates a stable self-signed code-signing identity in the login keychain.
#
# Why: ad-hoc signatures (`codesign --sign -`) have no stable identity, so macOS
# privacy (TCC) pins the Accessibility grant to the exact binary hash. Every
# rebuild then silently invalidates the grant: System Settings still shows
# ClipDeck as enabled, but AXIsProcessTrusted() returns false and ⌘V injection
# is skipped. Signing every build with the same certificate keeps the grant.
#
# Usage: Scripts/setup-local-signing.sh   (run once; build-app.sh picks it up)
set -euo pipefail

NAME="${CLIPDECK_LOCAL_IDENTITY:-ClipDeck Local Signing}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "==> Identity \"$NAME\" already exists in login keychain."
    exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cat > "$work/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

echo "==> Generating self-signed code-signing certificate \"$NAME\""
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$work/key.pem" -out "$work/cert.pem" -config "$work/cert.cnf" >/dev/null 2>&1

pass="clipdeck-$RANDOM$RANDOM"
# -legacy keeps the PKCS#12 readable by `security` on OpenSSL 3; LibreSSL ignores it.
openssl pkcs12 -export -legacy -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$work/id.p12" -passout "pass:$pass" >/dev/null 2>&1 \
  || openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$work/id.p12" -passout "pass:$pass"

security import "$work/id.p12" -k "$KEYCHAIN" -P "$pass" -T /usr/bin/codesign

echo "==> Done. Rebuild with Scripts/build-app.sh; it signs with \"$NAME\" automatically."
echo "    After installing that build, re-grant Accessibility ONE more time;"
echo "    later rebuilds keep the permission."
