#!/usr/bin/env bash
# Builds Slipway, copies it to /Applications and (re)installs the helper for that copy.
# Every build has a new code hash, so the helper must be reinstalled after each one.
source "$(dirname "$0")/common.sh"

"$ROOT/scripts/build-app.sh"
osascript -e 'quit app "Slipway"' >/dev/null 2>&1 || true
sleep 1
rm -rf /Applications/Slipway.app
ditto "$BUILD/Slipway.app" /Applications/Slipway.app
sudo /bin/bash /Applications/Slipway.app/Contents/Resources/install-helper.sh /Applications/Slipway.app "$(id -u)"
open /Applications/Slipway.app
echo "Installed /Applications/Slipway.app and its helper."
