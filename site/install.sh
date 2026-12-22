#!/bin/sh
# Installs Utter and its utter command:
#   curl -fsSL https://utter.entrypointlabs.xyz/install.sh | sh
# UTTER_INSTALL_DIR and UTTER_BIN_DIR change where they go; UTTER_NO_OPEN=1 skips opening the app.
set -eu

REPO="Gift-Stack/utter"
URL="https://github.com/$REPO/releases/latest/download/Utter.zip"
APP_DIR="${UTTER_INSTALL_DIR:-$HOME/Applications}"
BIN_DIR="${UTTER_BIN_DIR:-$HOME/.local/bin}"
APP="$APP_DIR/Utter.app"

fail() { printf 'Utter: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "Utter runs on macOS only."
[ "$(uname -m)" = arm64 ] || fail "Utter needs a Mac with Apple silicon."
version="$(sw_vers -productVersion)"
[ "${version%%.*}" -ge 26 ] || fail "Utter needs macOS 26 or later. This Mac has $version."

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "Downloading Utter..."
curl -fsSL "$URL" -o "$tmp/Utter.zip" || fail "Couldn't download $URL"
curl -fsSL "$URL.sha256" -o "$tmp/Utter.zip.sha256" || fail "Couldn't download the checksum for $URL"
(cd "$tmp" && shasum -a 256 -c Utter.zip.sha256 >/dev/null 2>&1) || fail "The download doesn't match its checksum. Nothing was installed."
ditto -x -k "$tmp/Utter.zip" "$tmp/unpacked"
[ -d "$tmp/unpacked/Utter.app" ] || fail "The download didn't contain Utter.app. Nothing was installed."

updating=0
if [ -d "$APP" ]; then
  updating=1
  if pgrep -f "$APP/Contents/MacOS/Utter" >/dev/null 2>&1; then
    echo "Quitting the running copy..."
    pkill -f "$APP/Contents/MacOS/Utter" || true
    sleep 1
  fi
fi

mkdir -p "$APP_DIR" "$BIN_DIR"
rm -rf "$APP"
ditto "$tmp/unpacked/Utter.app" "$APP"
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
ln -sf "$APP/Contents/Helpers/utter" "$BIN_DIR/utter"

echo "Installed $APP and $BIN_DIR/utter"
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "To use the utter command, add $BIN_DIR to your PATH:"
     echo "  echo 'export PATH=\"$BIN_DIR:\$PATH\"' >> ~/.zshrc" ;;
esac
[ "$updating" = 1 ] && echo "macOS may ask for Microphone and Accessibility again, since this is a new build."

if [ "${UTTER_NO_OPEN:-0}" != 1 ]; then
  open "$APP"
  echo "Utter is in your menu bar. Its setup page asks for the microphone, Accessibility and your dictation key."
fi
