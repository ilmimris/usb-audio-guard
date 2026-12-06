#!/usr/bin/env bash
set -euo pipefail

PLIST_LABEL="com.ilmimris.kiip-audio-guard"
PLIST_PATH="$HOME/Library/LaunchAgents/$PLIST_LABEL.plist"
BIN_PATH="$HOME/.local/bin/kiip-audio-guard"
SHARE_DIR="$HOME/.local/share/kiip-audio-guard"
UID_NUM="$(id -u)"

echo "Stopping LaunchAgent ($PLIST_LABEL)..."
launchctl bootout "gui/$UID_NUM/$PLIST_LABEL" 2>/dev/null || true

rm -f "$PLIST_PATH" "$BIN_PATH"
rm -rf "$SHARE_DIR"

echo "Uninstalled kiip-audio-guard."
