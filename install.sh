#!/bin/bash
# Installs dsync as a system LaunchDaemon (runs as root, every 30 seconds).
# Running as root lets it see every process's network connections and turn
# on kernel process accounting, which records every process that exits.
# Undo with uninstall.sh.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then exec sudo "$0" "$@"; fi

SRC="$(cd "$(dirname "$0")" && pwd)"
LABEL="com.local.dsync"
DIR="/Library/Application Support/$LABEL"
PLIST="/Library/LaunchDaemons/$LABEL.plist"

list_launch_items() {
    for d in /Users/*/Library/LaunchAgents /Library/LaunchAgents /Library/LaunchDaemons; do
        for f in "$d"/*; do [ -e "$f" ] && echo "$f"; done
    done
    return 0
}

# Everything root runs must be owned by root and not writable by anyone
# else, or another program could swap the script and get root.
install -d -o root -g wheel -m 700 "$DIR"
for f in dsync report.sh uninstall.sh; do
    install -o root -g wheel -m 755 "$SRC/$f" "$DIR/$f"
done

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$DIR/dsync</string>
    </array>
    <key>StartInterval</key>
    <integer>30</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>Nice</key>
    <integer>10</integer>
    <key>LowPriorityIO</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/dev/null</string>
    <key>StandardErrorPath</key>
    <string>/dev/null</string>
</dict>
</plist>
EOF
chown root:wheel "$PLIST"
chmod 644 "$PLIST"

# Snapshot of launch items now, so the report can show anything added later.
list_launch_items > "$DIR/launch-baseline.txt"

launchctl bootout "system/$LABEL" 2>/dev/null || true
launchctl bootstrap system "$PLIST"

echo "Installed. Sampling every 30 seconds, with process accounting on."
echo
echo "Tip: while it runs, open Activity Monitor for 2-3 minutes a few times."
echo "That gives the report something to compare 'watched' vs 'unwatched' against."
echo
echo "Read the report any time with:"
echo "  sudo \"$DIR/report.sh\""
echo "Remove everything with:"
echo "  sudo \"$DIR/uninstall.sh\""
