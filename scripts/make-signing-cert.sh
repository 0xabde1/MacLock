#!/bin/bash
# Creates a local, self-signed "maclock-local" code-signing identity in the login keychain.
# Signing with a stable identity keeps macOS privacy permissions (Accessibility) across rebuilds.
# Remove it later with: security delete-identity -c maclock-local
set -euo pipefail
if security find-identity -p codesigning 2>/dev/null | grep -q '"maclock-local"'; then
  echo "maclock-local already exists"; exit 0
fi
D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
cat > "$D/cs.cnf" <<'CNF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = maclock-local
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$D/key.pem" -out "$D/cert.pem" -days 3650 -config "$D/cs.cnf" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 12)"
/usr/bin/openssl pkcs12 -export -inkey "$D/key.pem" -in "$D/cert.pem" -out "$D/id.p12" -passout "pass:$PASS" -name maclock-local
security import "$D/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign
echo "created maclock-local; rebuild with ./build.sh"
