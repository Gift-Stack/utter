#!/bin/zsh
# Builds Utter.app and the utter command, signs them, and installs both.
#   scripts/bundle.sh            build, sign and install to ~/Applications
#   scripts/bundle.sh --no-install   build and sign into ./build only
#   scripts/bundle.sh --release      build the public download: build/Utter.zip and its checksum
set -euo pipefail

ROOT="${0:A:h:h}"
BUILD="$ROOT/build"
APP="$BUILD/Utter.app"
INSTALL_DIR="${UTTER_INSTALL_DIR:-$HOME/Applications}"
BIN_DIR="${UTTER_BIN_DIR:-$HOME/.local/bin}"
INSTALL=1
RELEASE=0
case "${1:-}" in
  --no-install) INSTALL=0 ;;
  --release) INSTALL=0; RELEASE=1 ;;
esac

cd "$ROOT"
echo "Building release binaries..."
swift build -c release --product UtterApp
swift build -c release --product utter
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN/UtterApp" "$APP/Contents/MacOS/Utter"
cp "$BIN/utter" "$APP/Contents/Helpers/utter"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [[ ! -f "$BUILD/AppIcon.icns" || scripts/make-icon.swift -nt "$BUILD/AppIcon.icns" ]]; then
  echo "Drawing the icon..."
  rm -rf "$BUILD/AppIcon.iconset"
  swift scripts/make-icon.swift "$BUILD/AppIcon.iconset"
  iconutil -c icns "$BUILD/AppIcon.iconset" -o "$BUILD/AppIcon.icns"
fi
cp "$BUILD/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
(( RELEASE )) && strip -S -x "$APP/Contents/MacOS/Utter" "$APP/Contents/Helpers/utter"

# A stable signing identity keeps macOS permissions (microphone, Accessibility) across rebuilds.
# The public download is signed ad hoc: an Apple Development certificate would put its owner's email in every copy.
IDENTITY=""
(( RELEASE )) || IDENTITY="${UTTER_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [[ -n "$IDENTITY" ]]; then
  echo "Signing with $IDENTITY"
  codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP/Contents/Helpers/utter"
  codesign --force --options runtime --timestamp=none --entitlements Resources/Utter.entitlements --sign "$IDENTITY" "$APP"
else
  (( RELEASE )) || echo "No signing identity found; signing ad hoc. macOS will ask for permissions again after each rebuild."
  codesign --force --sign - "$APP/Contents/Helpers/utter"
  codesign --force --entitlements Resources/Utter.entitlements --sign - "$APP"
fi
codesign --verify --strict "$APP"

if (( RELEASE )); then
  rm -f "$BUILD/Utter.zip" "$BUILD/Utter.zip.sha256"
  ditto -c -k --keepParent "$APP" "$BUILD/Utter.zip"
  (cd "$BUILD" && shasum -a 256 Utter.zip > Utter.zip.sha256)
  echo "Built $BUILD/Utter.zip"
elif (( INSTALL )); then
  mkdir -p "$INSTALL_DIR" "$BIN_DIR"
  if pgrep -xq Utter; then
    echo "Quitting the running copy..."
    osascript -e 'tell application id "dev.utter.app" to quit' >/dev/null 2>&1 || pkill -x Utter || true
    sleep 1
  fi
  rm -rf "$INSTALL_DIR/Utter.app"
  cp -R "$APP" "$INSTALL_DIR/Utter.app"
  ln -sf "$INSTALL_DIR/Utter.app/Contents/Helpers/utter" "$BIN_DIR/utter"
  echo "Installed $INSTALL_DIR/Utter.app and $BIN_DIR/utter"
else
  echo "Built $APP"
fi
