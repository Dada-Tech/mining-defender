#!/bin/bash
# Stops dsync, turns process accounting off, and removes everything
# install.sh created (including the logs).
if [ "$(id -u)" -ne 0 ]; then exec sudo "$0" "$@"; fi

LABEL="com.local.dsync"
DIR="/Library/Application Support/$LABEL"
PLIST="/Library/LaunchDaemons/$LABEL.plist"

launchctl bootout "system/$LABEL" 2>/dev/null || true
accton 2>/dev/null || true      # no argument = accounting off
rm -f "$PLIST"
rm -rf "$DIR"
echo "dsync removed and process accounting turned off."
