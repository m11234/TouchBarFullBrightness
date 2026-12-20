#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

TARGET_PCT="${1:-100}"

if ! command -v clang >/dev/null 2>&1; then
    echo "Error: 'clang' compiler not found."
    echo "Install Apple Command Line Tools first by running:"
    echo "  xcode-select --install"
    exit 1
fi

echo "==> Building TouchBarFullBrightness.app..."
make build

if [ -w "/Applications" ]; then
    INSTALL_DIR="/Applications"
else
    INSTALL_DIR="$HOME/Applications"
    mkdir -p "$INSTALL_DIR"
fi

DEST_APP="$INSTALL_DIR/TouchBarFullBrightness.app"
DEST_BIN="$DEST_APP/Contents/MacOS/TouchBarFullBrightness"

echo "==> Installing to $DEST_APP..."
rm -rf "$DEST_APP"
cp -R "build/TouchBarFullBrightness.app" "$DEST_APP"
codesign --force --deep --sign - "$DEST_APP" >/dev/null 2>&1 || true

echo "==> Locking Touch Bar brightness to ${TARGET_PCT}%..."
"$DEST_BIN" --set "$TARGET_PCT"

echo "==> Configuring automatic startup at login..."
"$DEST_BIN" --install-login

echo ""
echo "==> Current Touch Bar Status:"
"$DEST_BIN" --status
echo ""
echo "Done! Look for the sun icon in your macOS menu bar to adjust presets or quit anytime."
