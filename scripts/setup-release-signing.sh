#!/usr/bin/env bash
# One-time setup so GitHub Actions can sign releases with the same
# certificate as your local builds (scripts/create-signing-cert.sh). Same
# certificate = same app identity, so users keep their Accessibility and
# Microphone permissions across upgrades.
#
# 1. Export the certificate: Keychain Access → login → My Certificates →
#    right-click "Whisper Tool Local Signing" → Export… → save as .p12 and
#    choose a password.
# 2. scripts/setup-release-signing.sh ~/Desktop/WhisperToolSigning.p12
# 3. Delete the .p12 file.
#
# The certificate goes into a "release" environment that only v* tags can
# use, so no other branch, pull request or fork can read it. Needs the gh
# CLI, logged in with admin rights on the repo. Environments need a public
# repo (or a paid plan for private ones).
set -euo pipefail

P12="${1:-}"
[[ -f "$P12" ]] || { echo "usage: scripts/setup-release-signing.sh <exported-certificate.p12>" >&2; exit 2; }
command -v gh >/dev/null || { echo "Needs the GitHub CLI: brew install gh, then gh auth login." >&2; exit 1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
ENV_NAME="release"

read -r -s -p "Password you chose when exporting the .p12: " PASSWORD
echo
[[ -n "$PASSWORD" ]] || { echo "The password can't be empty." >&2; exit 1; }

# Check the password before uploading, if this Mac can.
if [[ "$(uname -s)" == "Darwin" ]]; then
  CHECK="$(mktemp -d)"
  trap 'security delete-keychain "$CHECK/check.keychain-db" 2>/dev/null || true; rm -rf "$CHECK"' EXIT
  security create-keychain -p check "$CHECK/check.keychain-db"
  security import "$P12" -k "$CHECK/check.keychain-db" -P "$PASSWORD" >/dev/null \
    || { echo "Couldn't open the .p12 with that password." >&2; exit 1; }
  security find-identity -p codesigning "$CHECK/check.keychain-db" | grep -q "Whisper Tool Local Signing" \
    || { echo "That .p12 doesn't contain the \"Whisper Tool Local Signing\" identity." >&2; exit 1; }
fi

echo "==> Creating the \"$ENV_NAME\" environment on $REPO (v* tags only)"
gh api --silent -X PUT "repos/$REPO/environments/$ENV_NAME" --input - <<'JSON'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
if ! gh api "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" -q '.branch_policies[].name' | grep -qx 'v\*'; then
  gh api --silent -X POST "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" -f name='v*' -f type=tag
fi

echo "==> Storing the certificate as environment secrets"
base64 < "$P12" | tr -d '\n' | gh secret set SIGNING_CERT_P12 --env "$ENV_NAME" --repo "$REPO"
printf '%s' "$PASSWORD" | gh secret set SIGNING_CERT_PASSWORD --env "$ENV_NAME" --repo "$REPO"

echo "Done. Now delete $P12. Releases: scripts/release.sh <version>"
