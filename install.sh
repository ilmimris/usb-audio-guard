#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
SHARE_DIR="$HOME/.local/share/usb-audio-guard"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
LOG_DIR="$HOME/Library/Logs"
PLIST_LABEL="com.ilmimris.usb-audio-guard"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$PLIST_LABEL.plist"
BIN_PATH="$BIN_DIR/usb-audio-guard"
UID_NUM="$(id -u)"

DEVICE_FILTER=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --device)
      if [[ $# -lt 2 ]]; then
        echo "Error: --device requires a value" >&2
        exit 2
      fi
      DEVICE_FILTER="$2"
      shift 2
      ;;
    --device=*)
      DEVICE_FILTER="${1#--device=}"
      shift
      ;;
    -h|--help)
      echo "Usage: ./install.sh [--device <name-substring>]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

mkdir -p "$BIN_DIR" "$SHARE_DIR" "$LAUNCH_AGENTS_DIR" "$LOG_DIR"

cp "$SCRIPT_DIR/main.swift" "$SHARE_DIR/main.swift"

echo "Compiling usb-audio-guard..."
swiftc -O \
  -framework CoreAudio \
  -framework AudioToolbox \
  -framework AppKit \
  "$SHARE_DIR/main.swift" \
  -o "$BIN_PATH"

DEVICE_XML=""
if [[ -n "$DEVICE_FILTER" ]]; then
  ESCAPED_FILTER="${DEVICE_FILTER//&/&amp;}"
  ESCAPED_FILTER="${ESCAPED_FILTER//</&lt;}"
  ESCAPED_FILTER="${ESCAPED_FILTER//>/&gt;}"
  DEVICE_XML="		<string>--device</string>
		<string>${ESCAPED_FILTER}</string>"
fi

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
${DEVICE_XML}
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>StandardOutPath</key>
	<string>$LOG_DIR/usb-audio-guard.log</string>
	<key>StandardErrorPath</key>
	<string>$LOG_DIR/usb-audio-guard.log</string>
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
echo "Note: macOS may show a one-time microphone permission prompt if your USB audio device exposes both input and output streams."
