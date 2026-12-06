#!/usr/bin/env bash
# Creates a self-signed code-signing certificate, "Whisper Tool Local
# Signing", in your login keychain. Run once per Mac. scripts/build-app.sh
# then signs with it instead of ad-hoc.
#
# Why: macOS ties Accessibility and Microphone permission to the app's code
# signature. Ad-hoc signatures change on every build, so every rebuild lost
# the grant. A certificate gives every build the same identity, so the grant
# survives rebuilds (and colleagues' upgrades, if you share zips signed with
# it).
#
# The certificate is self-signed: Gatekeeper still treats the app as from an
# unidentified developer, exactly as with ad-hoc signing. Keep the
# certificate (it's in Keychain Access → login → My Certificates) if you want
# future builds to keep the same identity. Deleting it means re-granting
# permissions once.
set -euo pipefail

NAME="Whisper Tool Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

[[ "$(uname -s)" == "Darwin" ]] || { echo "create-signing-cert.sh must run on macOS." >&2; exit 1; }

if security find-identity -p codesigning "$KEYCHAIN" | grep -q "\"$NAME\""; then
  echo "\"$NAME\" already exists. Nothing to do."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Random password for the temporary .p12 only. (Not "tr </dev/urandom | head":
# under pipefail, head closing the pipe kills tr with SIGPIPE and aborts.)
PASS="$(/usr/bin/openssl rand -hex 16)"

cat > "$TMP/cert.cnf" <<CNF
[ req ]
distinguished_name = dn
prompt = no
x509_extensions = ext
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

# Use the system's LibreSSL (/usr/bin/openssl): a Homebrew OpenSSL 3 writes
# .p12 files that `security import` can't read.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "$TMP/cert.cnf" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "$NAME" \
  -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -out "$TMP/cert.p12" -passout "pass:$PASS"

# -T lets codesign use the key. macOS may still ask once on the first build:
# click "Always Allow".
security import "$TMP/cert.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null

echo "Created \"$NAME\" in your login keychain."
echo "Next: scripts/build-app.sh --install, then reset and grant permissions once more:"
echo "  tccutil reset Accessibility io.github.iamduarte.whispertool"
echo "After that, rebuilds keep the permissions."
