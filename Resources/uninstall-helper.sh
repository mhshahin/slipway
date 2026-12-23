#!/bin/bash
# Removes the Slipway helper and puts DNS and the firewall back the way they were.
set -euo pipefail

label="app.slipway.helper"
dest="/Library/PrivilegedHelperTools/$label"

[[ "$(id -u)" -eq 0 ]] || { echo "must run as root" >&2; exit 77; }

/bin/launchctl bootout "system/$label" 2>/dev/null || true
if [[ -x "$dest/SlipwayHelper" ]]; then
  "$dest/SlipwayHelper" --cleanup || true
fi
/bin/rm -f "/Library/LaunchDaemons/$label.plist"
/bin/rm -rf "$dest"
