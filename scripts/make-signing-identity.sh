#!/usr/bin/env bash
# Create a self-signed code-signing identity for the Mac host, in its own
# keychain file under signing/ (git-ignored). Run once per machine.
#
# Why: macOS remembers Screen Recording and Accessibility approvals per code
# signature. An ad-hoc signature changes with every build, so every rebuild
# would need re-approving; a fixed certificate keeps the approvals.
#
# The keychain password below protects nothing: the key never leaves this
# machine and can sign only what you build here.
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="Quest Remote Local Signing"
PW=questremote-local-signing
DIR="$PWD/signing"
KC="$DIR/questremote-signing.keychain-db"
if [ -f "$KC" ]; then
    echo "already exists: $KC"
    exit 0
fi
mkdir -p "$DIR"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -out "$TMP/id.p12" -passout "pass:$PW" -name "$NAME"
security create-keychain -p "$PW" "$KC"
security set-keychain-settings "$KC" # no auto-lock
security import "$TMP/id.p12" -k "$KC" -P "$PW" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$PW" "$KC" >/dev/null

# codesign only finds identities in keychains on the user's search list. Add
# ours, keeping every existing entry intact (paths may contain spaces).
existing=()
while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line#\"}"
    line="${line%\"}"
    [ -n "$line" ] && existing+=("$line")
done < <(security list-keychains -d user)
security list-keychains -d user -s "${existing[@]}" "$KC"
echo "created $KC"
