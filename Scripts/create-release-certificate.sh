#!/bin/zsh
# Creates the self-signed certificate that GitHub Actions uses to sign releases.
#
# Why: without an Apple Developer ID, releases are ad-hoc signed, so every update
# has a new code identity and macOS silently drops the Accessibility grant. Signing
# every release with the same certificate keeps the grant across updates. It does
# not remove the first-launch Gatekeeper prompt; only Apple notarization does that.
#
# Usage: Scripts/create-release-certificate.sh <output directory>
# Run once, store the two values as repository secrets, and keep the backup safe:
# a new certificate means users re-grant Accessibility one more time.
set -euo pipefail

output="${1:-}"
if [[ -z "$output" ]]; then
    echo "Usage: $0 <output directory>" >&2
    exit 1
fi
mkdir -p "$output"
output="$(cd "$output" && pwd)"
p12="$output/clipdeck-release-signing.p12"
password_file="$output/clipdeck-release-signing.password"
for file in "$p12" "$password_file"; do
    if [[ -e "$file" ]]; then
        echo "Refusing to overwrite existing $file" >&2
        exit 1
    fi
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
umask 077

cat > "$work/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = ClipDeck Release Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 7300 \
    -keyout "$work/key.pem" -out "$work/cert.pem" -config "$work/cert.cnf" >/dev/null 2>&1

password="$(openssl rand -hex 24)"
# -legacy keeps the PKCS#12 readable by `security` on OpenSSL 3; LibreSSL ignores it.
openssl pkcs12 -export -legacy -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$p12" -passout "pass:$password" >/dev/null 2>&1 \
  || openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$p12" -passout "pass:$password"
printf '%s' "$password" > "$password_file"

cat <<EOF
==> Created $p12
    Password saved to $password_file

Add both as GitHub repository secrets (Settings → Secrets and variables → Actions),
or with the GitHub CLI:

    base64 -i "$p12" | gh secret set CLIPDECK_SIGNING_CERTIFICATE_BASE64
    gh secret set CLIPDECK_SIGNING_CERTIFICATE_PASSWORD < "$password_file"

Back up both files somewhere private (e.g. a password manager) and never commit them.
EOF
