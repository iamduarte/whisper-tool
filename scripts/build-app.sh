#!/usr/bin/env bash
# Builds "Whisper Tool.app" (Apple Silicon, macOS 14+), signs it and zips it
# for sharing. Output goes to ./dist. Published releases are built by
# .github/workflows/release.yml instead (see scripts/release.sh).
#
#   scripts/build-app.sh              # build the .app + dist/WhisperTool-<ver>.zip
#   scripts/build-app.sh --install    # also copy it to /Applications
#
# Signing: uses the "Whisper Tool Local Signing" certificate if it's in your
# keychain (create it once with scripts/create-signing-cert.sh), or the
# identity named in $CODESIGN_IDENTITY (the build fails if it's missing).
# Otherwise ad-hoc, which makes macOS forget the Accessibility permission on
# every rebuild.
#
# The .app is assembled in dist/app.noindex/: Spotlight skips folders ending
# in .noindex, so the build copy doesn't show up next to the installed app in
# Spotlight and Launchpad. With --install, the build copy is removed after
# copying.
#
# Needs Xcode or the Command Line Tools (xcode-select --install) and cmake.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

[[ "$(uname -s)" == "Darwin" ]] || { echo "build-app.sh must run on macOS." >&2; exit 1; }
[[ "$(uname -m)" == "arm64" ]] || { echo "Whisper Tool targets Apple Silicon only." >&2; exit 1; }

APP_NAME="Whisper Tool"
EXECUTABLE="WhisperTool"
DIST="$ROOT/dist"
STAGING="$DIST/app.noindex"
APP="$STAGING/$APP_NAME.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' App/Info.plist)"

echo "==> Building whisper.cpp (Metal)"
scripts/build-whisper.sh

echo "==> Building $EXECUTABLE (release)"
swift build -c release --product "$EXECUTABLE"
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "==> Assembling $APP_NAME.app"
# Older builds put the bundle directly in dist/. Forget and remove it.
if [[ -d "$DIST/$APP_NAME.app" ]]; then
  "$LSREGISTER" -u "$DIST/$APP_NAME.app" 2>/dev/null || true
  rm -rf "$DIST/$APP_NAME.app"
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
cp App/Info.plist "$APP/Contents/Info.plist"
# Resource bundles of dependencies (FluidAudio ships one for its TTS code,
# which we don't call, but keep the bundle so nothing can fail to find it).
shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
  cp -R "$bundle" "$APP/Contents/Resources/"
done
shopt -u nullglob
if [[ -f App/AppIcon.icns ]]; then
  cp App/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' "$APP/Contents/Info.plist"
fi

IDENTITY="${CODESIGN_IDENTITY:-}"
LOCAL_IDENTITY="Whisper Tool Local Signing"
if [[ -z "$IDENTITY" ]] && security find-identity -p codesigning | grep -q "\"$LOCAL_IDENTITY\""; then
  IDENTITY="$LOCAL_IDENTITY"
fi
if [[ -n "$IDENTITY" ]]; then
  echo "==> Signing with \"$IDENTITY\""
  codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
else
  echo "==> Ad-hoc signing (permissions reset on every rebuild; run scripts/create-signing-cert.sh once to fix)"
  codesign --force --sign - --timestamp=none "$APP"
fi
codesign --verify --verbose=1 "$APP"

echo "==> Zipping"
ZIP="$DIST/WhisperTool-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

if [[ "${1:-}" == "--install" ]]; then
  echo "==> Installing to /Applications"
  pkill -x "$EXECUTABLE" 2>/dev/null || true
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/"
  # Only the installed copy should exist, so Launchpad shows one icon.
  "$LSREGISTER" -u "$APP" 2>/dev/null || true
  rm -rf "$STAGING"
  echo
  echo "Installed: /Applications/$APP_NAME.app"
else
  echo
  echo "Built: $APP"
fi
echo "Share: $ZIP"
