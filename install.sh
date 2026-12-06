#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
SHARE_DIR="$HOME/.local/share/kiip-audio-guard"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
LOG_DIR="$HOME/Library/Logs"
PLIST_LABEL="com.ilmimris.kiip-audio-guard"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$PLIST_LABEL.plist"
BIN_PATH="$BIN_DIR/kiip-audio-guard"
UID_NUM="$(id -u)"

mkdir -p "$BIN_DIR" "$SHARE_DIR" "$LAUNCH_AGENTS_DIR" "$LOG_DIR"

cp "$SCRIPT_DIR/main.swift" "$SHARE_DIR/main.swift"

echo "Compiling kiip-audio-guard..."
swiftc -O \
  -framework CoreAudio \
  -framework AudioToolbox \
  -framework AppKit \
  "$SHARE_DIR/main.swift" \
  -o "$BIN_PATH"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$PLIST_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$BIN_PATH</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>StandardOutPath</key>
	<string>$LOG_DIR/kiip-audio-guard.log</string>
	<key>StandardErrorPath</key>
	<string>$LOG_DIR/kiip-audio-guard.log</string>
</dict>
</plist>
EOF

echo "Loading LaunchAgent ($PLIST_LABEL)..."
launchctl bootout "gui/$UID_NUM/$PLIST_LABEL" 2>/dev/null || true
for _ in {1..15}; do
  launchctl print "gui/$UID_NUM/$PLIST_LABEL" >/dev/null 2>&1 || break
  sleep 0.2
done
sleep 0.2

launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH"
echo "Installed and started $PLIST_LABEL."
echo "Note: macOS may show a one-time microphone permission prompt because KiiP M9 exposes both input and output streams."
