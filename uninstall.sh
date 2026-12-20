#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

APP_PATHS=(
    "/Applications/TouchBarFullBrightness.app"
    "$HOME/Applications/TouchBarFullBrightness.app"
)

UNINSTALLED_AGENT=0
for APP in "${APP_PATHS[@]}"; do
    BIN="$APP/Contents/MacOS/TouchBarFullBrightness"
    if [ -x "$BIN" ]; then
        if [ "$UNINSTALLED_AGENT" -eq 0 ]; then
            echo "==> Stopping background agent and restoring macOS Touch Bar auto-brightness..."
            "$BIN" --uninstall-login || true
            UNINSTALLED_AGENT=1
        fi
        echo "==> Removing $APP..."
        rm -rf "$APP"
    fi
done

if [ "$UNINSTALLED_AGENT" -eq 0 ]; then
    PLIST="$HOME/Library/LaunchAgents/com.local.touchbarfullbrightness.plist"
    launchctl bootout "gui/$(id -u)/com.local.touchbarfullbrightness" >/dev/null 2>&1 || true
    rm -f "$PLIST"
fi

defaults delete com.local.touchbarfullbrightness >/dev/null 2>&1 || true

echo "Done! TouchBarFullBrightness has been completely removed and native Touch Bar auto-brightness is restored."
